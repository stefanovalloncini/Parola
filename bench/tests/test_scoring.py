import unittest

from parolabench.scoring import align, pooled, score, word_errors

WORDS = ("alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima mike november oscar papa quebec "
         "romeo sierra tango uniform victor whiskey xray yankee zulu").split()


def truth(utterances, silences=(), language="en", duration=60.0):
    return {"language": language, "duration": duration, "silences": [{"start": a, "end": b} for a, b in silences],
            "utterances": [{"start": a, "end": b, "text": t} for a, b, t in utterances]}


def segs(*items):
    return [{"start": a, "end": b, "text": t} for a, b, t in items]


class WordErrorTests(unittest.TestCase):
    def test_identical_text_has_no_errors(self):
        self.assertEqual(word_errors(WORDS[:5], WORDS[:5]), {"ref": 5, "sub": 0, "del": 0, "ins": 0})

    def test_counts_each_kind_of_error(self):
        ref = ["the", "cat", "sat", "on", "the", "mat"]
        hyp = ["the", "bat", "sat", "the", "mat", "today"]
        self.assertEqual(word_errors(ref, hyp), {"ref": 6, "sub": 1, "del": 1, "ins": 1})

    def test_empty_hypothesis_deletes_everything(self):
        self.assertEqual(word_errors(WORDS[:4], []), {"ref": 4, "sub": 0, "del": 4, "ins": 0})

    def test_alignment_of_a_long_text_with_one_change_in_the_middle(self):
        ref = WORDS * 40
        hyp = list(ref)
        hyp[500] = "changed"
        ops = align(ref, hyp)
        self.assertEqual(sum(1 for op, _, _ in ops if op != "M"), 1)
        self.assertEqual(word_errors(ref, hyp)["sub"], 1)

    def test_a_long_text_past_the_exact_size_is_anchored_on_its_words(self):
        ref = ["w%d" % k for k in range(2500)]
        hyp = ref[:1000] + ref[1300:2400] + ["extra"] + ref[2400:]
        hyp[2000] = "changed"
        self.assertEqual(word_errors(ref, hyp), {"ref": 2500, "sub": 1, "del": 300, "ins": 1})


class ScoreTests(unittest.TestCase):
    def test_wer_from_segments_against_utterances(self):
        t = truth([(0.0, 4.0, "the cat sat on the mat")])
        s = score(t, segs((0.0, 4.0, "The cat sat on a mat.")))
        self.assertEqual((s["ref_words"], s["sub"], s["del"], s["ins"]), (6, 1, 0, 0))
        self.assertAlmostEqual(s["wer"], 1 / 6)

    def test_numbers_and_case_do_not_count_as_errors(self):
        t = truth([(0.0, 4.0, "it cost twenty five dollars")])
        self.assertEqual(score(t, segs((0.0, 4.0, "It cost 25 dollars.")))["wer"], 0.0)

    def test_a_missing_utterance_is_a_dropped_stretch(self):
        first, second = " ".join(WORDS[:8]), " ".join(WORDS[8:20])
        t = truth([(0.0, 4.0, first), (6.0, 16.0, second)])
        s = score(t, segs((0.0, 4.0, first)))
        self.assertEqual(len(s["dropped"]), 1)
        d = s["dropped"][0]
        self.assertEqual(d["words"], 12)
        self.assertGreaterEqual(d["start"], 6.0)
        self.assertLessEqual(d["end"], 16.0)
        self.assertGreater(s["dropped_seconds"], 5.0)

    def test_a_few_missing_words_are_not_a_dropped_stretch(self):
        text = " ".join(WORDS[:20])
        t = truth([(0.0, 20.0, text)])
        s = score(t, segs((0.0, 20.0, " ".join(WORDS[:8] + WORDS[11:20]))))
        self.assertEqual(s["del"], 3)
        self.assertEqual(s["dropped"], [])

    def test_word_times_from_the_reference_are_used(self):
        words = [[float(k), k + 0.5, w] for k, w in enumerate(WORDS[:20])]
        t = {"language": "en", "duration": 30.0, "silences": [],
             "utterances": [{"start": 0.0, "end": 20.0, "text": " ".join(WORDS[:20]), "words": words}]}
        s = score(t, segs((0.0, 5.0, " ".join(WORDS[:5]))))
        self.assertEqual(len(s["dropped"]), 1)
        self.assertAlmostEqual(s["dropped"][0]["start"], 5.25, places=2)

    def test_overlapping_speakers_are_read_in_word_time_order(self):
        t = {"language": "en", "duration": 10.0, "silences": [],
             "utterances": [{"start": 0.0, "end": 4.0, "text": "alpha bravo charlie delta",
                             "words": [[0.0, 0.5, "alpha"], [0.5, 1.0, "bravo"], [3.0, 3.5, "charlie"], [3.5, 4.0, "delta"]]},
                            {"start": 1.0, "end": 3.0, "text": "echo foxtrot",
                             "words": [[1.5, 2.0, "echo"], [2.0, 2.5, "foxtrot"]]}]}
        self.assertEqual(score(t, segs((0.0, 4.0, "alpha bravo echo foxtrot charlie delta")))["wer"], 0.0)

    def test_text_inside_a_known_silence(self):
        t = truth([(0.0, 5.0, "alpha bravo charlie"), (15.0, 20.0, "delta echo")], silences=[(5.0, 15.0)])
        s = score(t, segs((0.0, 5.0, "alpha bravo charlie"), (8.0, 11.0, "thanks for watching"),
                          (15.0, 20.0, "delta echo")))
        self.assertEqual(s["in_silence_words"], 3)
        self.assertEqual(s["in_silence"][0]["text"], "thanks for watching")

    def test_a_segment_that_runs_into_speech_is_not_text_in_silence(self):
        t = truth([(0.0, 5.0, "alpha bravo charlie"), (15.0, 20.0, "delta echo")], silences=[(5.0, 15.0)])
        s = score(t, segs((3.0, 7.0, "alpha bravo charlie"), (15.0, 20.0, "delta echo")))
        self.assertEqual(s["in_silence"], [])

    def test_short_silences_are_not_checked(self):
        t = truth([(0.0, 5.0, "alpha"), (7.0, 9.0, "bravo")], silences=[(5.0, 7.0)])
        s = score(t, segs((0.0, 5.0, "alpha"), (5.2, 6.8, "hello"), (7.0, 9.0, "bravo")))
        self.assertEqual(s["in_silence"], [])

    def test_repeated_words_and_phrases(self):
        t = truth([(0.0, 10.0, "we go")])
        self.assertEqual(score(t, segs((0.0, 10.0, "yes yes yes yes yes yes")))["repeats"][0]["times"], 6)
        self.assertEqual(score(t, segs((0.0, 10.0, "yes yes yes yes yes")))["repeats"], [])
        phrase = score(t, segs((0.0, 10.0, "we go we go we go we go")))["repeats"]
        self.assertEqual((phrase[0]["words"], phrase[0]["times"]), ("we go", 4))
        self.assertEqual(score(t, segs((0.0, 10.0, "we go we go we go")))["repeats"], [])
        triple = score(t, segs((0.0, 10.0, "one more time one more time one more time")))["repeats"]
        self.assertEqual(triple[0]["times"], 3)

    def test_the_same_segment_three_times_is_a_repeat(self):
        t = truth([(0.0, 10.0, "hello")])
        s = score(t, segs((0.0, 2.0, "Hello."), (2.0, 4.0, "Thank you."), (4.0, 6.0, "Thank you."), (6.0, 8.0, "Thank you.")))
        self.assertEqual(len(s["repeats"]), 1)

    def test_long_insertions_and_filler_lines(self):
        t = truth([(0.0, 3.0, "alpha bravo charlie")])
        s = score(t, segs((0.0, 3.0, "alpha bravo charlie"), (3.0, 6.0, "please subscribe to the channel for more videos")))
        self.assertEqual(len(s["inserted"]), 1)
        self.assertEqual(s["inserted"][0]["words"], 8)
        self.assertEqual(len(s["filler_lines"]), 1)

    def test_no_text_on_a_voiced_file(self):
        s = score(truth([(0.0, 3.0, "alpha bravo")]), [])
        self.assertTrue(s["no_speech"])
        self.assertEqual(s["wer"], 1.0)

    def test_speed_is_audio_time_over_wall_time(self):
        t = truth([(0.0, 3.0, "alpha")], duration=100.0)
        self.assertEqual(score(t, segs((0.0, 3.0, "alpha")), wall=10.0)["speed"], 10.0)
        self.assertIsNone(score(t, segs((0.0, 3.0, "alpha")))["speed"])

    def test_italian_reference_uses_the_italian_normaliser(self):
        t = truth([(0.0, 3.0, "Perché ventitré?")], language="it")
        self.assertEqual(score(t, segs((0.0, 3.0, "perche 23")))["wer"], 0.0)

    def test_a_mixed_file_normalises_both_sides_the_same_way(self):
        t = truth([(0.0, 3.0, "the rent is due tomorrow")], language="it+en")
        t["utterances"][0]["language"] = "en"
        self.assertEqual(score(t, segs((0.0, 3.0, "The rent is due tomorrow.")))["wer"], 0.0)


class PooledTests(unittest.TestCase):
    def test_pools_errors_over_words_and_audio_over_wall_time(self):
        rows = [{"ref_words": 10, "errors": 1, "wall": 5.0, "duration": 50.0},
                {"ref_words": 30, "errors": 3, "wall": 15.0, "duration": 150.0}]
        p = pooled(rows)
        self.assertAlmostEqual(p["wer"], 0.1)
        self.assertAlmostEqual(p["speed"], 10.0)
        self.assertEqual(p["files"], 2)

    def test_failed_runs_count_as_files_without_words(self):
        p = pooled([{"ref_words": 10, "errors": 2, "wall": 1.0, "duration": 10.0}, {"failed": "exit 1"}])
        self.assertEqual((p["files"], p["failed"]), (2, 1))
        self.assertAlmostEqual(p["wer"], 0.2)


if __name__ == "__main__":
    unittest.main()
