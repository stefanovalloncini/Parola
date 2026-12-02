import unittest

from parolabench.normalise import normalise


class EnglishTests(unittest.TestCase):
    def test_case_punctuation_and_spelling(self):
        self.assertEqual(normalise("Mr. Smith's colour, OK?", "en"), ["mister", "smith", "s", "color", "okay"])

    def test_number_words_become_digits(self):
        self.assertEqual(normalise("twenty five", "en"), ["25"])
        self.assertEqual(normalise("twenty-five", "en"), normalise("25", "en"))
        self.assertEqual(normalise("in nineteen ninety", "en"), ["in", "1990"])
        self.assertEqual(normalise("a hundred and five", "en"), ["105"])
        self.assertEqual(normalise("one thousand two hundred", "en"), ["1200"])

    def test_digits_lose_separators_and_percent_is_spelled(self):
        self.assertEqual(normalise("1,000 people", "en"), ["1000", "people"])
        self.assertEqual(normalise("25%", "en"), ["25", "percent"])

    def test_fillers_are_dropped(self):
        self.assertEqual(normalise("Um, so, uh, yes", "en"), ["so", "yes"])

    def test_sound_tags_are_dropped_but_other_brackets_are_speech(self):
        self.assertEqual(normalise("[MUSIC] hello <unk> (laughs) world *coughs*", "en"), ["hello", "world"])
        self.assertEqual(normalise("(hello) there", "en"), ["hello", "there"])

    def test_dashes_and_curly_quotes(self):
        self.assertEqual(normalise("Hello—world “don’t”", "en"), ["hello", "world", "don", "t"])

    def test_oh_and_lone_scales_stay_words(self):
        self.assertEqual(normalise("oh thousand", "en"), ["oh", "thousand"])


class ItalianTests(unittest.TestCase):
    def test_accents_and_apostrophes(self):
        self.assertEqual(normalise("Perché l’acqua è così", "it"), ["perche", "l", "acqua", "e", "cosi"])

    def test_number_words_become_digits(self):
        self.assertEqual(normalise("ventitré", "it"), ["23"])
        self.assertEqual(normalise("trentuno", "it"), ["31"])
        self.assertEqual(normalise("duemilasei", "it"), ["2006"])
        self.assertEqual(normalise("centottanta", "it"), ["180"])
        self.assertEqual(normalise("mille", "it"), ["1000"])
        self.assertEqual(normalise("duemilasei", "it"), normalise("2006", "it"))

    def test_articles_are_not_numbers(self):
        self.assertEqual(normalise("un gatto e una casa", "it"), ["un", "gatto", "e", "una", "casa"])

    def test_percent_and_thousands(self):
        self.assertEqual(normalise("il 5% dei casi", "it"), ["il", "5", "percento", "dei", "casi"])
        self.assertEqual(normalise("cinque per cento", "it"), normalise("5 %", "it"))
        self.assertEqual(normalise("1.000 persone", "it"), ["1000", "persone"])

    def test_fillers_are_dropped(self):
        self.assertEqual(normalise("Ehm, allora, mh", "it"), ["allora"])

    def test_english_number_words_are_left_alone(self):
        self.assertEqual(normalise("twenty", "it"), ["twenty"])


class MixedTests(unittest.TestCase):
    def test_both_languages_numbers(self):
        self.assertEqual(normalise("ventitré and twenty three", "it+en"), ["23", "and", "23"])

    def test_region_codes_pick_the_language(self):
        self.assertEqual(normalise("twenty", "en-GB"), ["20"])
        self.assertEqual(normalise("venti", "it-IT"), ["20"])


if __name__ == "__main__":
    unittest.main()
