"""Audio for the test files, standard library only: WAV in and out, afconvert (part of macOS) for FLAC, Ogg and
sample-rate changes, and the signal work for the noisy and reverberant copies in plain Python."""
import array
import cmath
import hashlib
import math
import os
import random
import struct
import subprocess
import sys
import tempfile

SR = 16000
FS = 32767.0


def read_wav(path):
    """(samples as array('h'), sample rate) from a mono 16-bit or 32-bit float WAV."""
    with open(path, "rb") as f:
        data = f.read()
    if data[:4] != b"RIFF" or data[8:12] != b"WAVE":
        raise ValueError("%s is not a WAV file" % path)
    pos, fmt, pcm = 12, None, None
    while pos + 8 <= len(data):
        cid, size = data[pos:pos + 4], struct.unpack("<I", data[pos + 4:pos + 8])[0]
        body = data[pos + 8:pos + 8 + size]
        if cid == b"fmt ":
            tag, channels, rate = struct.unpack("<HHI", body[:8])
            bits = struct.unpack("<H", body[14:16])[0]
            if tag == 0xFFFE:
                tag = struct.unpack("<H", body[24:26])[0]
            fmt = (tag, channels, rate, bits)
        elif cid == b"data":
            pcm = body
        pos += 8 + size + (size & 1)
    if fmt is None or pcm is None:
        raise ValueError("%s has no fmt or data chunk" % path)
    tag, channels, rate, bits = fmt
    if channels != 1:
        raise ValueError("%s has %d channels; mono expected" % (path, channels))
    if tag == 1 and bits == 16:
        out = array.array("h")
        out.frombytes(pcm[:len(pcm) // 2 * 2])
        if sys.byteorder != "little":
            out.byteswap()
        return out, rate
    if tag == 3 and bits == 32:
        floats = array.array("f")
        floats.frombytes(pcm[:len(pcm) // 4 * 4])
        return array.array("h", (max(-32768, min(32767, math.floor(v * 32768.0 + 0.5))) for v in floats)), rate
    raise ValueError("%s: unsupported WAV format %d/%d bits" % (path, tag, bits))


def write_wav(path, samples, rate=SR):
    data = array.array("h", samples)
    if sys.byteorder != "little":
        data.byteswap()
    raw = data.tobytes()
    head = b"RIFF" + struct.pack("<I", 36 + len(raw)) + b"WAVEfmt " + \
        struct.pack("<IHHIIHH", 16, 1, 1, rate, rate * 2, 2, 16) + b"data" + struct.pack("<I", len(raw))
    os.makedirs(os.path.dirname(os.path.abspath(path)), exist_ok=True)
    with open(path + ".part", "wb") as f:
        f.write(head + raw)
    os.replace(path + ".part", path)


def pcm_sha256(samples):
    data = array.array("h", samples)
    if sys.byteorder != "little":
        data.byteswap()
    return hashlib.sha256(data.tobytes()).hexdigest()


def afconvert(src, dest, data_format, file_format="WAVE", channels=1):
    subprocess.run(["/usr/bin/afconvert", "-f", file_format, "-d", data_format, "-c", str(channels), src, dest],
                   check=True, capture_output=True)


def decode(path, rate=SR):
    """Mono 16-bit samples at `rate` from any file macOS can read (WAV directly, FLAC and Ogg through afconvert)."""
    if path.lower().endswith(".wav"):
        samples, r = read_wav(path)
        if r == rate:
            return samples
    with tempfile.TemporaryDirectory() as tmp:
        out = os.path.join(tmp, "x.wav")
        afconvert(path, out, "LEI16@%d" % rate)
        samples, _ = read_wav(out)
        return samples


def encode_flac(samples, path, rate=SR):
    with tempfile.TemporaryDirectory() as tmp:
        wav = os.path.join(tmp, "x.wav")
        write_wav(wav, samples, rate)
        afconvert(wav, path + ".part", "flac", file_format="flac")
        os.replace(path + ".part", path)


def mulaw_round_trip(samples, rate=SR, out_rate=8000):
    """Samples at `out_rate` after a G.711 mu-law encode and decode (afconvert resamples on the way)."""
    with tempfile.TemporaryDirectory() as tmp:
        a, b, c = (os.path.join(tmp, n) for n in ("a.wav", "b.wav", "c.wav"))
        write_wav(a, samples, rate)
        afconvert(a, b, "ulaw@%d" % out_rate)
        afconvert(b, c, "LEI16@%d" % out_rate)
        return read_wav(c)[0]


def to_int16(values):
    return array.array("h", (max(-32768, min(32767, int(round(v)))) for v in values))


def silence(seconds, rate=SR):
    return array.array("h", bytes(2 * int(round(seconds * rate))))


def rms(values):
    return math.sqrt(sum(v * v for v in values) / max(1, len(values)))


def speech_rms(values, utterances, rate=SR):
    total, n = 0.0, 0
    for u in utterances:
        part = values[int(u["start"] * rate):int(u["end"] * rate)]
        total += sum(v * v for v in part)
        n += len(part)
    return math.sqrt(total / max(1, n))


def dbfs(x):
    return 20 * math.log10(max(x, 1e-9) / FS)


def looped(values, n):
    out = list(values)
    while len(out) < n:
        out.extend(values[:n - len(out)])
    return out[:n]


def mix(speech, noise, utterances, snr_db):
    """`noise` (looped to length) added under `speech` so the speech RMS over its utterances sits `snr_db` above it."""
    n = looped(noise, len(speech))
    g = speech_rms(speech, utterances) / max(rms(n), 1e-9) / 10 ** (snr_db / 20.0)
    return [a + g * b for a, b in zip(speech, n)]


def level(values, utterances, target_dbfs):
    g = FS * 10 ** (target_dbfs / 20.0) / max(speech_rms(values, utterances), 1e-9)
    return [v * g for v in values]


def protect(values, ceiling=0.97):
    peak = max(abs(v) for v in values) or 1.0
    g = min(1.0, ceiling * FS / peak)
    return [v * g for v in values]


def biquad(values, kind, freq, rate=SR, q=1 / math.sqrt(2)):
    """A two-pole low-pass or high-pass filter (RBJ cookbook), run once over `values`."""
    w = 2 * math.pi * freq / rate
    alpha = math.sin(w) / (2 * q)
    cw = math.cos(w)
    if kind == "lowpass":
        b0, b1, b2 = (1 - cw) / 2, 1 - cw, (1 - cw) / 2
    else:
        b0, b1, b2 = (1 + cw) / 2, -(1 + cw), (1 + cw) / 2
    a0, a1, a2 = 1 + alpha, -2 * cw, 1 - alpha
    b0, b1, b2, a1, a2 = b0 / a0, b1 / a0, b2 / a0, a1 / a0, a2 / a0
    out = [0.0] * len(values)
    x1 = x2 = y1 = y2 = 0.0
    for i, x in enumerate(values):
        y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        out[i] = y
        x2, x1, y2, y1 = x1, x, y1, y
    return out


def pink_noise(n, seed):
    """Pink noise (Paul Kellet's filter over seeded white noise), RMS about 1."""
    rng = random.Random(seed)
    b0 = b1 = b2 = b3 = b4 = b5 = b6 = 0.0
    out = [0.0] * n
    for i in range(n):
        w = rng.gauss(0.0, 1.0)
        b0 = 0.99886 * b0 + w * 0.0555179
        b1 = 0.99332 * b1 + w * 0.0750759
        b2 = 0.96900 * b2 + w * 0.1538520
        b3 = 0.86650 * b3 + w * 0.3104856
        b4 = 0.55000 * b4 + w * 0.5329522
        b5 = -0.7616 * b5 - w * 0.0168980
        out[i] = b0 + b1 + b2 + b3 + b4 + b5 + b6 + w * 0.5362
        b6 = w * 0.115926
    g = 1.0 / max(rms(out), 1e-9)
    return [v * g for v in out]


def room_response(rt60, drr_db, seed, rate=SR):
    """A synthetic room: the direct path, then exponentially decaying noise from 4 ms on, with the given reverberation
    time and direct-to-reverberant ratio."""
    rng = random.Random(seed)
    n = int(rt60 * 1.2 * rate)
    pre = int(0.004 * rate)
    tail = [0.0] * n
    for i in range(pre, n):
        tail[i] = rng.gauss(0, 1) * 10 ** (-3.0 * (i - pre) / (rt60 * rate))
    scale = math.sqrt(10 ** (-drr_db / 10.0) / sum(v * v for v in tail))
    h = [v * scale for v in tail]
    h[0] = 1.0
    return h


def _fft(a, inverse=False):
    """In-place radix-2 FFT of a list of complex numbers whose length is a power of two."""
    n = len(a)
    j = 0
    for i in range(1, n):
        bit = n >> 1
        while j & bit:
            j ^= bit
            bit >>= 1
        j |= bit
        if i < j:
            a[i], a[j] = a[j], a[i]
    sign = 1.0 if inverse else -1.0
    size = 2
    while size <= n:
        half = size // 2
        tw = [cmath.exp(complex(0.0, sign * 2.0 * math.pi * k / size)) for k in range(half)]
        if half < n // size:
            for k in range(half):
                w = tw[k]
                top = a[k::size]
                bottom = [v * w for v in a[k + half::size]]
                a[k::size] = [x + y for x, y in zip(top, bottom)]
                a[k + half::size] = [x - y for x, y in zip(top, bottom)]
        else:
            for start in range(0, n, size):
                top = a[start:start + half]
                bottom = [v * w for v, w in zip(a[start + half:start + size], tw)]
                a[start:start + half] = [x + y for x, y in zip(top, bottom)]
                a[start + half:start + size] = [x - y for x, y in zip(top, bottom)]
        size *= 2
    if inverse:
        for i in range(n):
            a[i] /= n
    return a


def convolve(values, h):
    """`values` convolved with `h` (overlap-add FFT), cut to the length of `values`."""
    n = 1
    while n < 4 * len(h):
        n *= 2
    step = n - len(h) + 1
    hf = _fft([complex(v) for v in h] + [0j] * (n - len(h)))
    out = [0.0] * (len(values) + n)
    for start in range(0, len(values), step):
        block = values[start:start + step]
        spec = _fft([complex(v) for v in block] + [0j] * (n - len(block)))
        y = _fft([x * y for x, y in zip(spec, hf)], inverse=True)
        for k in range(len(block) + len(h) - 1):
            out[start + k] += y[k].real
    return out[:len(values)]
