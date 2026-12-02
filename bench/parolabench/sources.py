"""The public corpora the test files are built from: official addresses, pinned checksums, licences.

A file is downloaded once into the cache and checked against its SHA-256 before anything reads it. A folder passed
with --local that already holds a file of the same name, size and checksum is used in place instead.
"""
import hashlib
import json
import os
import shutil
import sys
import tarfile
import urllib.request
import zipfile

FLEURS = "https://huggingface.co/datasets/google/fleurs/resolve/70bb2e84b976b7e960aa89f1c648e09c59f894dd/data/it_it/"
AMI = "https://groups.inf.ed.ac.uk/ami/AMICorpusMirror/amicorpus/"
COMMONS = "https://upload.wikimedia.org/wikipedia/commons/"
CC_BY = "https://creativecommons.org/licenses/by/4.0/"

SOURCES = {
    "librispeech": {
        "file": "test-other.tar.gz", "size": 328757843,
        "sha256": "d09c181bba5cf717b3dee7d4d592af11a3ee3a09e08ae025c5506f6ebe961c29",
        "url": "https://www.openslr.org/resources/12/test-other.tar.gz",
        "corpus": "LibriSpeech ASR corpus, test-other", "page": "https://www.openslr.org/12/",
        "licence": "CC BY 4.0", "licence_url": CC_BY,
        "credit": "V. Panayotov, G. Chen, D. Povey, S. Khudanpur, \"LibriSpeech: an ASR corpus based on public domain "
                  "audio books\", ICASSP 2015. Read by LibriVox volunteers (public domain recordings).",
    },
    "fleurs-audio": {
        "file": "test.tar.gz", "size": 657731057,
        "sha256": "97dbaedbfa52f4fa4a7b380be90b343066330b8526e1a88f5ab9f82f71f1758e",
        "url": FLEURS + "audio/test.tar.gz",
        "corpus": "FLEURS, Italian (it_it), test split", "page": "https://huggingface.co/datasets/google/fleurs",
        "licence": "CC BY 4.0", "licence_url": CC_BY,
        "credit": "A. Conneau et al., \"FLEURS: Few-shot Learning Evaluation of Universal Representations of Speech\", "
                  "IEEE SLT 2022. The sentences come from FLoRes-101 (CC BY-SA 4.0).",
    },
    "fleurs-text": {
        "file": "test.tsv", "size": 561609,
        "sha256": "af1a6d7295547d283441e2ea2e6f24f41d9b26098b47fe3d588930cd053c7b08",
        "url": FLEURS + "test.tsv",
        "corpus": "FLEURS, Italian (it_it), test split transcriptions", "page": "https://huggingface.co/datasets/google/fleurs",
        "licence": "CC BY 4.0", "licence_url": CC_BY, "credit": "As above.",
    },
    "ami-ES2004d": {
        "file": "ES2004d.Mix-Headset.wav", "size": 71113346,
        "sha256": "3cfce3297ebb7faeb53c02727eea5e9f2c76e9ed4b62db3b03d73e66836e91f3",
        "url": AMI + "ES2004d/audio/ES2004d.Mix-Headset.wav",
        "corpus": "AMI Meeting Corpus, ES2004d, headset mix", "page": "https://groups.inf.ed.ac.uk/ami/corpus/",
        "licence": "CC BY 4.0", "licence_url": CC_BY,
        "credit": "J. Carletta et al., \"The AMI Meeting Corpus: A Pre-Announcement\", MLMI 2005.",
    },
    "ami-IS1009c": {
        "file": "IS1009c.Mix-Headset.wav", "size": 58268093,
        "sha256": "f317910070db0f2649315decbb34686d648bbe9dc3f7576710184f4d572bdbcc",
        "url": AMI + "IS1009c/audio/IS1009c.Mix-Headset.wav",
        "corpus": "AMI Meeting Corpus, IS1009c, headset mix", "page": "https://groups.inf.ed.ac.uk/ami/corpus/",
        "licence": "CC BY 4.0", "licence_url": CC_BY, "credit": "As above.",
    },
    "ami-annotations": {
        "file": "ami_public_manual_1.6.2.zip", "size": 22887865,
        "sha256": "b56e5babb2496b8795deeeda7e71178d7fbc9963f94276cf2a3f4b56ebbc9f9d",
        "url": "https://groups.inf.ed.ac.uk/ami/AMICorpusAnnotations/ami_public_manual_1.6.2.zip",
        "corpus": "AMI Meeting Corpus, manual annotations 1.6.2", "page": "https://groups.inf.ed.ac.uk/ami/download/",
        "licence": "CC BY 4.0", "licence_url": CC_BY, "credit": "As above.",
    },
    "demand-cafe": {
        "file": "PCAFETER_16k.zip", "size": 107431494,
        "sha256": "89be7194b83cd583c4b12f4bf7c19e9cf0e612b95312e9f4aedc968cd811bcd5",
        "url": "https://zenodo.org/records/1227121/files/PCAFETER_16k.zip",
        "corpus": "DEMAND noise database, PCAFETER (cafeteria)", "page": "https://zenodo.org/records/1227121",
        "licence": "CC BY 4.0 (as listed on the Zenodo record)", "licence_url": CC_BY,
        "credit": "J. Thiemann, N. Ito, E. Vincent, \"The Diverse Environments Multi-channel Acoustic Noise Database "
                  "(DEMAND)\", ICA 2013, doi:10.5281/zenodo.1227121.",
    },
    "demand-street": {
        "file": "STRAFFIC_16k.zip", "size": 118572691,
        "sha256": "2df9b444afb3b789df92d96cb6f58a50653cdbbbe7e7e74fcd9de2af6385fbea",
        "url": "https://zenodo.org/records/1227121/files/STRAFFIC_16k.zip",
        "corpus": "DEMAND noise database, STRAFFIC (street traffic)", "page": "https://zenodo.org/records/1227121",
        "licence": "CC BY 4.0 (as listed on the Zenodo record)", "licence_url": CC_BY, "credit": "As above.",
    },
    "music-band": {
        "file": "usmb-1906.ogg", "size": 1840346,
        "sha256": "90ed6bbb9554a5d6ffc63f599704dc185209e4155eaef1d501554a468ee32095",
        "url": COMMONS + "3/3a/1906_-_Scott_Joplin%27s_Maple_Leaf_Rag_%281899%29_played_by_the_United_States_Marine_Band.ogg",
        "corpus": "Maple Leaf Rag, United States Marine Band, 1906 recording",
        "page": "https://commons.wikimedia.org/wiki/File:1906_-_Scott_Joplin%27s_Maple_Leaf_Rag_(1899)_played_by_the_United_States_Marine_Band.ogg",
        "licence": "Public domain", "licence_url": "https://creativecommons.org/publicdomain/mark/1.0/",
        "credit": "Scott Joplin (composer), United States Marine Band (performers).",
    },
    "music-piano": {
        "file": "joplin-piano-1916.ogg", "size": 2082809,
        "sha256": "61c283d86ad73ef3501baba554705793b7101ad68b8d8b011f252b14ab284646",
        "url": COMMONS + "d/db/Maple_leaf_rag_-_played_by_Scott_Joplin_1916_V2.ogg",
        "corpus": "Maple Leaf Rag, played by Scott Joplin, 1916 piano roll",
        "page": "https://commons.wikimedia.org/wiki/File:Maple_leaf_rag_-_played_by_Scott_Joplin_1916_V2.ogg",
        "licence": "Public domain", "licence_url": "https://creativecommons.org/publicdomain/mark/1.0/",
        "credit": "Scott Joplin (composer and performer).",
    },
}

USER_AGENT = "parola-bench/1"


class SourceError(Exception):
    pass


def sha256_of(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for block in iter(lambda: f.read(1 << 20), b""):
            h.update(block)
    return h.hexdigest()


class Store:
    """Where the downloads live (`cache`/downloads) and which local folders may already hold them."""

    def __init__(self, cache, local=()):
        self.cache = os.path.abspath(os.path.expanduser(cache))
        self.local = [os.path.abspath(os.path.expanduser(d)) for d in local]
        self.checked_path = os.path.join(self.cache, "checked.json")
        try:
            with open(self.checked_path) as f:
                self.checked = json.load(f)
        except (OSError, ValueError):
            self.checked = {}

    def _verified(self, path, src):
        st = os.stat(path)
        if st.st_size != src["size"]:
            return False
        key = "%s|%d|%d" % (path, st.st_size, int(st.st_mtime))
        if self.checked.get(key) != src["sha256"]:
            if sha256_of(path) != src["sha256"]:
                return False
            self.checked[key] = src["sha256"]
            os.makedirs(self.cache, exist_ok=True)
            with open(self.checked_path, "w") as f:
                json.dump(self.checked, f, indent=1)
        return True

    def _in_local(self, src):
        for root in self.local:
            for d, _, files in os.walk(root):
                if src["file"] in files:
                    p = os.path.join(d, src["file"])
                    if self._verified(p, src):
                        return p
        return None

    def path(self, key, download=True):
        """The verified local path of source `key`, downloading it when allowed and missing."""
        src = SOURCES[key]
        own = os.path.join(self.cache, "downloads", key, src["file"])
        if os.path.exists(own) and self._verified(own, src):
            return own
        found = self._in_local(src)
        if found:
            return found
        if not download:
            raise SourceError("%s is not in the cache; run `bench.py fetch` first" % src["file"])
        self._download(src, own)
        return own

    def _download(self, src, dest):
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        part = dest + ".part"
        print("downloading %s (%.0f MB) from %s" % (src["file"], src["size"] / 1e6, src["url"]), file=sys.stderr)
        h = hashlib.sha256()
        req = urllib.request.Request(src["url"], headers={"User-Agent": USER_AGENT})
        with urllib.request.urlopen(req, timeout=60) as r, open(part, "wb") as f:
            for block in iter(lambda: r.read(1 << 20), b""):
                h.update(block)
                f.write(block)
        if h.hexdigest() != src["sha256"]:
            os.remove(part)
            raise SourceError("%s: checksum mismatch (got %s); the file was not kept" % (src["url"], h.hexdigest()))
        os.replace(part, dest)


def _safe_target(root, name):
    target = os.path.normpath(os.path.join(root, name))
    if os.path.isabs(name) or not target.startswith(root + os.sep):
        raise SourceError("unsafe path in archive: %r" % name)
    return target


def extract_tar(archive, root, wanted):
    """Copies the regular-file members `wanted(name)` accepts out of a tar archive into `root`; returns their count."""
    root = os.path.abspath(root)
    n = 0
    with tarfile.open(archive, "r|*") as tar:
        for member in tar:
            if not member.isfile() or not wanted(member.name):
                continue
            target = _safe_target(root, member.name)
            if os.path.exists(target) and os.path.getsize(target) == member.size:
                continue
            os.makedirs(os.path.dirname(target), exist_ok=True)
            with tar.extractfile(member) as src, open(target + ".part", "wb") as dst:
                shutil.copyfileobj(src, dst)
            os.replace(target + ".part", target)
            n += 1
    return n


def extract_zip(archive, root, wanted):
    root = os.path.abspath(root)
    n = 0
    with zipfile.ZipFile(archive) as z:
        for info in z.infolist():
            if info.is_dir() or not wanted(info.filename):
                continue
            target = _safe_target(root, info.filename)
            if os.path.exists(target) and os.path.getsize(target) == info.file_size:
                continue
            os.makedirs(os.path.dirname(target), exist_ok=True)
            with z.open(info) as src, open(target + ".part", "wb") as dst:
                shutil.copyfileobj(src, dst)
            os.replace(target + ".part", target)
            n += 1
    return n
