"""Text normalisers: the reference and every transcript go through the same one before words are compared.

Both languages: Unicode NFKC, lower case, accents folded, apostrophes and punctuation to spaces, sound tags such as
[music] or (laughs) dropped, thousands separators removed, "%" and "per cent(o)" as one word, filler words (uh, um,
ehm) dropped.
English: number words to digits ("twenty five" -> 25, "nineteen ninety" -> 1990) and a few spelling variants
(ok/okay, British -our and -ise). Italian: number words to digits ("ventitré" -> 23, "duemilasei" -> 2006).
"""
import re
import unicodedata

FILLERS = {
    "en": {"uh", "um", "uhm", "umm", "uhh", "hmm", "hm", "mm", "mmm", "mhm", "mmhmm", "uhhuh", "ah", "eh", "er", "erm",
           "huh"},
    "it": {"ehm", "eh", "uhm", "um", "mh", "mm", "mmm", "hmm", "hm", "uh", "ah", "ahm", "mhm"},
}

SPELLING = {"ok": "okay", "colour": "color", "colours": "colors", "favourite": "favorite", "centre": "center",
            "behaviour": "behavior", "realise": "realize", "realised": "realized", "organise": "organize",
            "organised": "organized", "recognise": "recognize", "analyse": "analyze", "grey": "gray", "labour": "labor",
            "honour": "honor", "neighbour": "neighbor", "programme": "program", "travelling": "traveling",
            "cancelled": "canceled", "mr": "mister", "mrs": "missus", "dr": "doctor", "st": "saint"}

SOUND_TAGS = ["laughs?", "laughter", "laughing", "applause", "music", "coughs?", "coughing", "inaudible", "silence",
              "noise", "background noise", "sighs?", "risate", "ride", "applausi", "musica", "tosse", "silenzio",
              "rumore", "incomprensibile", "blank_audio", "speaking [a-z]+", "parla in [a-z]+"]

EN_UNITS = {"zero": 0, "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8,
            "nine": 9, "ten": 10, "eleven": 11, "twelve": 12, "thirteen": 13, "fourteen": 14, "fifteen": 15,
            "sixteen": 16, "seventeen": 17, "eighteen": 18, "nineteen": 19}
EN_TENS = {"twenty": 20, "thirty": 30, "forty": 40, "fifty": 50, "sixty": 60, "seventy": 70, "eighty": 80, "ninety": 90}
EN_SCALES = {"hundred": 100, "thousand": 1000, "million": 10 ** 6, "billion": 10 ** 9}

IT_UNITS = {"zero": 0, "uno": 1, "due": 2, "tre": 3, "quattro": 4, "cinque": 5, "sei": 6, "sette": 7, "otto": 8,
            "nove": 9, "dieci": 10, "undici": 11, "dodici": 12, "tredici": 13, "quattordici": 14, "quindici": 15,
            "sedici": 16, "diciassette": 17, "diciotto": 18, "diciannove": 19}
IT_TENS = {"venti": 20, "trenta": 30, "quaranta": 40, "cinquanta": 50, "sessanta": 60, "settanta": 70, "ottanta": 80,
           "novanta": 90}


def language_key(language):
    """"en", "it" or "mixed" (a file that switches between Italian and English) from a code such as en-GB or it+en."""
    code = (language or "en").lower()
    if "+" in code:
        return "mixed"
    return "it" if code.startswith("it") else "en"


def fold(text):
    text = unicodedata.normalize("NFKC", text or "").lower()
    for quote in ("’", "‘", "`", "´"):
        text = text.replace(quote, "'")
    return "".join(c for c in unicodedata.normalize("NFKD", text) if not unicodedata.combining(c))


def it_number(token):
    """An Italian number written as one word ("ventitre", "duemilasei", "centottanta"), else None."""
    if not token or not token.isalpha():
        return None
    if token in IT_UNITS:
        return IT_UNITS[token]
    for word, value in IT_TENS.items():
        for stem in (word, word[:-1]):  # venti, vent(uno)
            if token.startswith(stem):
                rest = token[len(stem):]
                if rest == "" and stem == word:
                    return value
                if rest and rest in IT_UNITS and 1 <= IT_UNITS[rest] <= 9 and (stem == word) == (rest[0] not in "aeiou"):
                    return value + IT_UNITS[rest]
    if "mila" in token:
        head, _, rest = token.partition("mila")
        h = it_number(head)
        r = it_number(rest) if rest else 0
        if h and h > 1 and r is not None:
            return h * 1000 + r
    if token.startswith("mille"):
        rest = token[5:]
        r = it_number(rest) if rest else 0
        if r is not None:
            return 1000 + r
    for c in ("cento", "cent"):
        if c in token:
            head, _, rest = token.partition(c)
            h = 1 if head == "" else it_number(head)
            if c == "cent" and not rest.startswith("o"):
                continue
            r = it_number(rest) if rest else 0
            if h and 1 <= h <= 9 and r is not None and r < 100:
                return h * 100 + r
    return None


def en_numbers(words):
    """Runs of English number words to digits; a "nineteen ninety" pair makes a year."""
    words = ["one" if w == "a" and k + 1 < len(words) and words[k + 1] in EN_SCALES else w for k, w in enumerate(words)]
    out, i = [], 0
    while i < len(words):
        w = words[i]
        if (w not in EN_UNITS and w not in EN_TENS and w not in EN_SCALES) or (w in EN_SCALES and w != "hundred"):
            out.append(w)
            i += 1
            continue
        years, total, cur, j, used = [], 0, None, i, False
        while j < len(words):
            x = words[j]
            if x in EN_UNITS:
                v = EN_UNITS[x]
                if cur is None:
                    cur = v
                elif cur % 10 == 0 and cur % 100 >= 20 and v < 10:
                    cur += v
                elif cur >= 100 and cur % 100 == 0:
                    cur += v
                else:
                    break
            elif x in EN_TENS:
                v = EN_TENS[x]
                if cur is None:
                    cur = v
                elif cur >= 100 and cur % 100 == 0:
                    cur += v
                elif 11 <= cur <= 99 and not total:
                    years.append(cur * 100 + v)
                    cur = None
                    j += 1
                    nxt = words[j] if j < len(words) else ""
                    if nxt in EN_UNITS and EN_UNITS[nxt] < 10:
                        years[-1] += EN_UNITS[nxt]
                        j += 1
                    used = True
                    break
                else:
                    break
            elif x in EN_SCALES:
                if cur is None:
                    break
                if x == "hundred":
                    cur *= 100
                else:
                    total += cur * EN_SCALES[x]
                    cur = None
            elif x == "and" and cur is not None and cur >= 100 and j + 1 < len(words) and \
                    (words[j + 1] in EN_UNITS or words[j + 1] in EN_TENS):
                pass
            else:
                break
            j += 1
            used = True
        if not used:
            out.append(w)
            i += 1
            continue
        out += [str(y) for y in years] if years else [str(total + (cur or 0))]
        i = j
    return out


def normalise(text, language):
    """The words of `text` after normalising for `language` (en, it, or a code such as it+en for mixed speech)."""
    lang = language_key(language)
    t = fold(text)
    t = re.sub(r"\[[^\]]{0,40}\]|<[^>]{0,40}>|\*[^*]{0,40}\*", " ", t)
    t = re.sub(r"\((?:%s)\)" % "|".join(SOUND_TAGS), " ", t)
    t = re.sub(r"(?<=\d)[,.](?=\d{3}(?!\d))", "", t)
    t = re.sub(r"\s*%", " percent" if lang == "en" else " percento", t)
    t = re.sub(r"\bper\s+cent(o?)\b", r"percent\1", t)
    t = re.sub(r"[^\w\s]|_", " ", t)
    out = []
    for w in t.split():
        w = SPELLING.get(w, w)
        if (w in FILLERS["en"] and lang in ("en", "mixed")) or (w in FILLERS["it"] and lang in ("it", "mixed")):
            continue
        if lang in ("it", "mixed"):
            n = it_number(w)
            if n is not None:
                w = str(n)
        out.append(w)
    if lang in ("en", "mixed"):
        out = en_numbers(out)
    return out
