# Quick set: sources and licences

These recordings are built by `bench/bench.py build quick --update` from two public corpora. In each file the utterances listed are joined with pauses, one of them 10 seconds long. The `.babble10` copies add six-talker babble at 10 dB SNR, made from the other LibriSpeech utterances listed with them. Nothing else is changed. Each `.json` beside a recording holds its true text and where each utterance sits.

- **LibriSpeech ASR corpus**, test-other, by Vassil Panayotov, Guoguo Chen, Daniel Povey and Sanjeev Khudanpur ([openslr.org/12](https://www.openslr.org/12/)), licensed [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). The corpus is built from LibriVox recordings of public-domain books; the readers are named below.
- **FLEURS**, Italian test split, by Alexis Conneau et al. (Google) ([huggingface.co/datasets/google/fleurs](https://huggingface.co/datasets/google/fleurs)), licensed [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/). Its sentences come from FLoRes-101 ([github.com/facebookresearch/flores](https://github.com/facebookresearch/flores)), licensed [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/). The readers are not named in the corpus.

## en-1.flac

| utterance | reader | from |
|---|---|---|
| 533-131562-0014 | Ana Simao (LibriVox reader 533) | Tenant of Wildfell Hall, Chapter XL |
| 3080-5040-0031 | breathe (LibriVox reader 3080) | Love Letters of Dorothy Osborne, 13 - Letters 61-65 |
| 3005-163391-0015 | Ken Tischler (LibriVox reader 3005) | Adventures of Huckleberry Finn (version 3), Chapter 24 |
| 1998-29455-0027 | Sonja (LibriVox reader 1998) | Harding's Luck, 03 - Burglars Part 1 |
| 6128-63240-0007 | Isabelle Brasme (LibriVox reader 6128) | Bostonians, Vol. 1 & 2, Book 1, Chapter 1 |

## en-2.flac

| utterance | reader | from |
|---|---|---|
| 8188-269290-0036 | Matthew Calvin (LibriVox reader 8188) | Girls of St. Wode's, CHAPTER 18 - THE GUILD OF ST. ELIZABETH |
| 7975-280076-0003 | William A Crenshaw (LibriVox reader 7975) | Story of Cole Younger, by Himself, 20 - Laurels Unsought |
| 3331-159605-0020 | Peggy (LibriVox reader 3331) | Old-Fashioned Girl (version 2), Nipped in the Bud |
| 3764-168670-0045 | Gabrielle Lambrick (LibriVox reader 3764) | Miserables Vol. 2, Bk 08 Ch 04: In Which Jean Valjean Has Quite the Air... |
| 2414-128291-0021 | Ashwin Jain (LibriVox reader 2414) | Thus Spake Zarathustra: A Book for All and None, Part 4: LXVIII. The Voluntary Beggar |

## it-1.flac

| utterance | reader | from |
|---|---|---|
| FLEURS it_it test, sentence 1996 (12758785955469357417.wav) | not named (female) | FLoRes-101 |
| FLEURS it_it test, sentence 1668 (7259671666891426057.wav) | not named (female) | FLoRes-101 |
| FLEURS it_it test, sentence 1705 (1842037167873295152.wav) | not named (female) | FLoRes-101 |
| FLEURS it_it test, sentence 1831 (5830689108717682239.wav) | not named (female) | FLoRes-101 |
| FLEURS it_it test, sentence 1797 (17997640579627203290.wav) | not named (female) | FLoRes-101 |
| FLEURS it_it test, sentence 1858 (6574151596858710683.wav) | not named (female) | FLoRes-101 |

## it-2.flac

| utterance | reader | from |
|---|---|---|
| FLEURS it_it test, sentence 1995 (18298836049935641837.wav) | not named (female) | FLoRes-101 |
| FLEURS it_it test, sentence 1943 (18082994823058473808.wav) | not named (female) | FLoRes-101 |
| FLEURS it_it test, sentence 1994 (1529426847196676572.wav) | not named (female) | FLoRes-101 |
| FLEURS it_it test, sentence 1766 (4041859456656545918.wav) | not named (female) | FLoRes-101 |
| FLEURS it_it test, sentence 1703 (13686425341231579548.wav) | not named (female) | FLoRes-101 |
| FLEURS it_it test, sentence 1920 (4509707654661734991.wav) | not named (female) | FLoRes-101 |

## en-1.babble10.flac

`en-1.flac` with 6-talker babble from other LibriSpeech readers at 10 dB SNR. The babble is made from:

| utterance | reader | from |
|---|---|---|
| 1688-142285-0030 | winam (LibriVox reader 1688) | North and South, Chapter 11 |
| 3764-168671-0016 | Gabrielle Lambrick (LibriVox reader 3764) | Miserables Vol. 2, Bk 08 Ch 05: It Is Not Necessary to Be Drunk... |
| 7105-2330-0018 | jennycbnyn (LibriVox reader 7105) | Toys of Peace, Canossa |
| 6432-63722-0052 | Ditchdog (LibriVox reader 6432) | Diamond Cross Mystery, No Alimony |
| 8188-269290-0032 | Matthew Calvin (LibriVox reader 8188) | Girls of St. Wode's, CHAPTER 18 - THE GUILD OF ST. ELIZABETH |
| 5764-299665-0043 | Herman Roskams (LibriVox reader 5764) | Works Of Robert G. Ingersoll, Volume 4, What Is Religion? |
| 4350-9170-0004 | willem (LibriVox reader 4350) | Kingdom of God is within you, 07 - Significance of compulsory service |
| 5484-24317-0001 | Nastassia (LibriVox reader 5484) | Arachne, Book 2, Chapter 7 |
| 5484-24318-0011 | Nastassia (LibriVox reader 5484) | Arachne, Book 2, Chapter 8 |
| 6070-63485-0000 | Saab (LibriVox reader 6070) | Mysteries of Paris - Volume 1, Chapter 07 - "Your Money or your Life" |
| 4198-61336-0010 | Examinfo (LibriVox reader 4198) | Myths of Babylonia and Assyria, 23 - Chapter 19: Assyria's Age of Splendour (Part 1) |
| 8131-117016-0015 | Christian Alexander (LibriVox reader 8131) | Police Your Planet, 04 Captain Murdoch |
| 2609-156975-0013 | Ian Hatley (LibriVox reader 2609) | Making of a Nation: The Beginnings of Israel's History, Study VIII: THE TRAINING OF A STATESMAN Pt. 1: 1. The Egyptian Background; 2. The Making of a Loyal Patriot; 3. The School of the Wilderness |
| 4294-35475-0009 | Jessamy Gloor (LibriVox reader 4294) | Gate of the Giant Scissors, 02 - A New Fairy Tale |
| 7902-96592-0009 | Kyle Van DeGlast (LibriVox reader 7902) | Cutlass and Cudgel, Chapter 13 |
| 4294-9934-0002 | Jessamy Gloor (LibriVox reader 4294) | Miserables Vol. 3, Bk 04 Ch 06 |
| 5442-41169-0000 | oneiros81 (LibriVox reader 5442) | Anna Karenina, Book 6, Book 6, Chapter 29 |
| 5484-24318-0005 | Nastassia (LibriVox reader 5484) | Arachne, Book 2, Chapter 8 |
| 3528-168669-0048 | minimoose83 (LibriVox reader 3528) | Miserables Vol. 2, Bk 08 Ch 03: Mother Innocente |
| 7975-280085-0007 | William A Crenshaw (LibriVox reader 7975) | Story of Cole Younger, by Himself, 29 - A Chase to the Death |
| 2033-164914-0018 | Filippo Gioachin (LibriVox reader 2033) | Book of A Thousand Nights and a Night (Arabian Nights), Volume 02, Seventy-second Night, the Seventy-third Night, the Seventy-fourth Night |
| 3538-142836-0013 | Wyndelyn (LibriVox reader 3538) | Book of Household Management, 072 - Chapter 30. General Observations on Preserves, Confectionery, Ices, and Dessert Dishes. |
| 2033-164916-0005 | Filippo Gioachin (LibriVox reader 2033) | Book of A Thousand Nights and a Night (Arabian Nights), Volume 02, Seventy-seventh Night, the Seventy-eighth Night |
| 8131-117017-0002 | Christian Alexander (LibriVox reader 8131) | Police Your Planet, 05 Recall |
| 3764-168670-0043 | Gabrielle Lambrick (LibriVox reader 3764) | Miserables Vol. 2, Bk 08 Ch 04: In Which Jean Valjean Has Quite the Air... |
| 5764-299665-0012 | Herman Roskams (LibriVox reader 5764) | Works Of Robert G. Ingersoll, Volume 4, What Is Religion? |
| 4294-9934-0024 | Jessamy Gloor (LibriVox reader 4294) | Miserables Vol. 3, Bk 04 Ch 06 |
| 3538-163622-0001 | Wyndelyn (LibriVox reader 3538) | Red Fairy Book, 35 - The Seven Foals |
| 5484-24318-0008 | Nastassia (LibriVox reader 5484) | Arachne, Book 2, Chapter 8 |
| 5484-24318-0003 | Nastassia (LibriVox reader 5484) | Arachne, Book 2, Chapter 8 |
| 7902-96595-0010 | Kyle Van DeGlast (LibriVox reader 7902) | Cutlass and Cudgel, Chapter 16 |
| 6070-63485-0005 | Saab (LibriVox reader 6070) | Mysteries of Paris - Volume 1, Chapter 07 - "Your Money or your Life" |
| 4350-10919-0033 | willem (LibriVox reader 4350) | Anna Karenina, Book 2, Book 2 Chapter 01 |
| 4350-10919-0020 | willem (LibriVox reader 4350) | Anna Karenina, Book 2, Book 2 Chapter 01 |
| 8280-266249-0065 | AlaynaMay (LibriVox reader 8280) | Elsie's Motherhood, Chapter Twenty-Three |
| 6432-63723-0012 | Ditchdog (LibriVox reader 6432) | Diamond Cross Mystery, The Odd Coin |
| 8131-117016-0009 | Christian Alexander (LibriVox reader 8131) | Police Your Planet, 04 Captain Murdoch |
| 367-130732-0032 | Kathleen Dang (LibriVox reader 367) | Bohemian San Francisco, Lobsters and Lobsters/recipe, King of Shell Fish/recipe, Lobster In Miniature/recipe |
| 5764-299665-0009 | Herman Roskams (LibriVox reader 5764) | Works Of Robert G. Ingersoll, Volume 4, What Is Religion? |
| 2414-128291-0005 | Ashwin Jain (LibriVox reader 2414) | Thus Spake Zarathustra: A Book for All and None, Part 4: LXVIII. The Voluntary Beggar |
| 3764-168670-0047 | Gabrielle Lambrick (LibriVox reader 3764) | Miserables Vol. 2, Bk 08 Ch 04: In Which Jean Valjean Has Quite the Air... |
| 2609-156975-0026 | Ian Hatley (LibriVox reader 2609) | Making of a Nation: The Beginnings of Israel's History, Study VIII: THE TRAINING OF A STATESMAN Pt. 1: 1. The Egyptian Background; 2. The Making of a Loyal Patriot; 3. The School of the Wilderness |
| 2414-128291-0001 | Ashwin Jain (LibriVox reader 2414) | Thus Spake Zarathustra: A Book for All and None, Part 4: LXVIII. The Voluntary Beggar |
| 3331-159605-0003 | Peggy (LibriVox reader 3331) | Old-Fashioned Girl (version 2), Nipped in the Bud |
| 4350-9170-0055 | willem (LibriVox reader 4350) | Kingdom of God is within you, 07 - Significance of compulsory service |
| 8131-117016-0057 | Christian Alexander (LibriVox reader 8131) | Police Your Planet, 04 Captain Murdoch |
| 2609-156975-0004 | Ian Hatley (LibriVox reader 2609) | Making of a Nation: The Beginnings of Israel's History, Study VIII: THE TRAINING OF A STATESMAN Pt. 1: 1. The Egyptian Background; 2. The Making of a Loyal Patriot; 3. The School of the Wilderness |
| 5484-24317-0018 | Nastassia (LibriVox reader 5484) | Arachne, Book 2, Chapter 7 |
| 367-130732-0024 | Kathleen Dang (LibriVox reader 367) | Bohemian San Francisco, Lobsters and Lobsters/recipe, King of Shell Fish/recipe, Lobster In Miniature/recipe |
| 8461-281231-0015 | Allie Cingi (LibriVox reader 8461) | Junior Classics Volume 5: Stories That Never Grow Old, 46 - Ivanhoe, Part 3 |
| 3528-168669-0096 | minimoose83 (LibriVox reader 3528) | Miserables Vol. 2, Bk 08 Ch 03: Mother Innocente |
| 1688-142285-0070 | winam (LibriVox reader 1688) | North and South, Chapter 11 |
| 5442-41168-0026 | oneiros81 (LibriVox reader 5442) | Anna Karenina, Book 6, Book 6, Chapter 28 |
| 7902-96592-0029 | Kyle Van DeGlast (LibriVox reader 7902) | Cutlass and Cudgel, Chapter 13 |
| 8188-269288-0001 | Matthew Calvin (LibriVox reader 8188) | Girls of St. Wode's, CHAPTER 16 - FRESHERS |
| 4852-28311-0007 | Arthur Piantadosi (LibriVox reader 4852) | Mr. Wicker's Window (Version 2), 02 - Chapter 2 |
| 1688-142285-0053 | winam (LibriVox reader 1688) | North and South, Chapter 11 |
| 3528-168656-0007 | minimoose83 (LibriVox reader 3528) | Miserables Vol. 2, Bk 06 Ch 09: A Century Under a Guimpe |
| 3997-180297-0031 | Sophia Choi (LibriVox reader 3997) | Camille, 15 - Chapter 15 |
| 7018-75788-0013 | FSharp (LibriVox reader 7018) | Book of A Thousand Nights and a Night (Arabian Nights), Volume 06, 08 - Five Hundred and Fifty-eighth Night to Five Hundred and Sixtieth Night |
| 4294-35475-0006 | Jessamy Gloor (LibriVox reader 4294) | Gate of the Giant Scissors, 02 - A New Fairy Tale |
| 3997-180297-0006 | Sophia Choi (LibriVox reader 3997) | Camille, 15 - Chapter 15 |
| 4198-61336-0022 | Examinfo (LibriVox reader 4198) | Myths of Babylonia and Assyria, 23 - Chapter 19: Assyria's Age of Splendour (Part 1) |
| 4198-12259-0001 | Examinfo (LibriVox reader 4198) | Gargantua and Pantagruel, Book I, Chapter 1.V.The Discourse of the Drinkers |
| 2609-156975-0016 | Ian Hatley (LibriVox reader 2609) | Making of a Nation: The Beginnings of Israel's History, Study VIII: THE TRAINING OF A STATESMAN Pt. 1: 1. The Egyptian Background; 2. The Making of a Loyal Patriot; 3. The School of the Wilderness |
| 8461-258277-0007 | Allie Cingi (LibriVox reader 8461) | Book of A Thousand Nights and a Night (Arabian Nights), Volume 07, Seven Hundred and Eighteenth Night to Seven Hundred and Twentieth Night |
| 6938-70848-0020 | Simmy (LibriVox reader 6938) | Ten Days that Shook the World, 16 - The Peasants' Congress |
| 5484-24317-0009 | Nastassia (LibriVox reader 5484) | Arachne, Book 2, Chapter 7 |
| 5484-24317-0016 | Nastassia (LibriVox reader 5484) | Arachne, Book 2, Chapter 7 |
| 6070-86745-0003 | Saab (LibriVox reader 6070) | Count of Monte Cristo (version 2), Chapter XXXIX - The Guests |
| 5764-299665-0082 | Herman Roskams (LibriVox reader 5764) | Works Of Robert G. Ingersoll, Volume 4, What Is Religion? |
| 4852-28312-0026 | Arthur Piantadosi (LibriVox reader 4852) | Mr. Wicker's Window (Version 2), 03 - Chapter 3 |
| 5484-24317-0022 | Nastassia (LibriVox reader 5484) | Arachne, Book 2, Chapter 7 |
| 2033-164915-0003 | Filippo Gioachin (LibriVox reader 2033) | Book of A Thousand Nights and a Night (Arabian Nights), Volume 02, Seventy-fifth Night, the Seventy-sixth Night |

## it-1.babble10.flac

`it-1.flac` with 6-talker babble from other LibriSpeech readers at 10 dB SNR. The babble is made from:

| utterance | reader | from |
|---|---|---|
| 6128-63240-0019 | Isabelle Brasme (LibriVox reader 6128) | Bostonians, Vol. 1 & 2, Book 1, Chapter 1 |
| 3764-168671-0036 | Gabrielle Lambrick (LibriVox reader 3764) | Miserables Vol. 2, Bk 08 Ch 05: It Is Not Necessary to Be Drunk... |
| 7105-2340-0032 | jennycbnyn (LibriVox reader 7105) | Toys of Peace, The Seven Cream Jugs |
| 4294-9934-0028 | Jessamy Gloor (LibriVox reader 4294) | Miserables Vol. 3, Bk 04 Ch 06 |
| 1998-15444-0009 | Sonja (LibriVox reader 1998) | Aids to Forensic Medicine and Toxicology, Duty of Pract thru Detect of Poison |
| 7902-96595-0013 | Kyle Van DeGlast (LibriVox reader 7902) | Cutlass and Cudgel, Chapter 16 |
| 6070-86744-0024 | Saab (LibriVox reader 6070) | Count of Monte Cristo (version 2), Chapter XXXVIII - The Compact |
| 367-293981-0003 | Kathleen Dang (LibriVox reader 367) | Don Quixote - Vol. 1, Chapter 17 |
| 3005-163391-0013 | Ken Tischler (LibriVox reader 3005) | Adventures of Huckleberry Finn (version 3), Chapter 24 |
| 2414-128291-0025 | Ashwin Jain (LibriVox reader 2414) | Thus Spake Zarathustra: A Book for All and None, Part 4: LXVIII. The Voluntary Beggar |
| 2414-128292-0014 | Ashwin Jain (LibriVox reader 2414) | Thus Spake Zarathustra: A Book for All and None, Part 4: LXIX. The Shadow |
| 8131-117029-0003 | Christian Alexander (LibriVox reader 8131) | Police Your Planet, 17 Security Payoff |
| 3005-163390-0015 | Ken Tischler (LibriVox reader 3005) | Adventures of Huckleberry Finn (version 3), Chapter 23 |
| 1998-29454-0015 | Sonja (LibriVox reader 1998) | Harding's Luck, 02 - Tinkler and the Moonflower Part 2 |
| 1998-15444-0014 | Sonja (LibriVox reader 1998) | Aids to Forensic Medicine and Toxicology, Duty of Pract thru Detect of Poison |
| 3080-5040-0008 | breathe (LibriVox reader 3080) | Love Letters of Dorothy Osborne, 13 - Letters 61-65 |
| 2609-156975-0029 | Ian Hatley (LibriVox reader 2609) | Making of a Nation: The Beginnings of Israel's History, Study VIII: THE TRAINING OF A STATESMAN Pt. 1: 1. The Egyptian Background; 2. The Making of a Loyal Patriot; 3. The School of the Wilderness |
| 3005-163399-0001 | Ken Tischler (LibriVox reader 3005) | Adventures of Huckleberry Finn (version 3), Chapter 32 |
| 7105-2340-0031 | jennycbnyn (LibriVox reader 7105) | Toys of Peace, The Seven Cream Jugs |
| 3997-180297-0021 | Sophia Choi (LibriVox reader 3997) | Camille, 15 - Chapter 15 |
| 2609-156975-0017 | Ian Hatley (LibriVox reader 2609) | Making of a Nation: The Beginnings of Israel's History, Study VIII: THE TRAINING OF A STATESMAN Pt. 1: 1. The Egyptian Background; 2. The Making of a Loyal Patriot; 3. The School of the Wilderness |
| 8131-117029-0015 | Christian Alexander (LibriVox reader 8131) | Police Your Planet, 17 Security Payoff |
| 533-1066-0019 | Ana Simao (LibriVox reader 533) | Circular Staircase, WHEN CHURCHYARDS YAWN |
| 6070-86744-0001 | Saab (LibriVox reader 6070) | Count of Monte Cristo (version 2), Chapter XXXVIII - The Compact |
| 3538-163622-0009 | Wyndelyn (LibriVox reader 3538) | Red Fairy Book, 35 - The Seven Foals |
| 4198-61336-0002 | Examinfo (LibriVox reader 4198) | Myths of Babylonia and Assyria, 23 - Chapter 19: Assyria's Age of Splendour (Part 1) |
| 7902-96591-0024 | Kyle Van DeGlast (LibriVox reader 7902) | Cutlass and Cudgel, Chapter 12 |
| 5764-299665-0062 | Herman Roskams (LibriVox reader 5764) | Works Of Robert G. Ingersoll, Volume 4, What Is Religion? |
| 7902-96594-0005 | Kyle Van DeGlast (LibriVox reader 7902) | Cutlass and Cudgel, Chapter 15 |
| 2033-164915-0001 | Filippo Gioachin (LibriVox reader 2033) | Book of A Thousand Nights and a Night (Arabian Nights), Volume 02, Seventy-fifth Night, the Seventy-sixth Night |
| 3997-180297-0002 | Sophia Choi (LibriVox reader 3997) | Camille, 15 - Chapter 15 |
| 533-131562-0005 | Ana Simao (LibriVox reader 533) | Tenant of Wildfell Hall, Chapter XL |
| 8131-117016-0025 | Christian Alexander (LibriVox reader 8131) | Police Your Planet, 04 Captain Murdoch |
| 4350-9170-0002 | willem (LibriVox reader 4350) | Kingdom of God is within you, 07 - Significance of compulsory service |
| 3005-163390-0005 | Ken Tischler (LibriVox reader 3005) | Adventures of Huckleberry Finn (version 3), Chapter 23 |
| 2609-169640-0009 | Ian Hatley (LibriVox reader 2609) | Great Pirate Stories, 03 - The Malay Proas |
| 3331-159609-0015 | Peggy (LibriVox reader 3331) | Old-Fashioned Girl (version 2), The Woman Who Did Not Dare |
| 8461-258277-0015 | Allie Cingi (LibriVox reader 8461) | Book of A Thousand Nights and a Night (Arabian Nights), Volume 07, Seven Hundred and Eighteenth Night to Seven Hundred and Twentieth Night |
| 367-130732-0028 | Kathleen Dang (LibriVox reader 367) | Bohemian San Francisco, Lobsters and Lobsters/recipe, King of Shell Fish/recipe, Lobster In Miniature/recipe |
| 8461-278226-0013 | Allie Cingi (LibriVox reader 8461) | Henry Dunbar, A Discovery At The Luxembourg |
| 8188-269288-0030 | Matthew Calvin (LibriVox reader 8188) | Girls of St. Wode's, CHAPTER 16 - FRESHERS |
| 2414-128291-0004 | Ashwin Jain (LibriVox reader 2414) | Thus Spake Zarathustra: A Book for All and None, Part 4: LXVIII. The Voluntary Beggar |
| 8131-117017-0030 | Christian Alexander (LibriVox reader 8131) | Police Your Planet, 05 Recall |
| 5764-299665-0002 | Herman Roskams (LibriVox reader 5764) | Works Of Robert G. Ingersoll, Volume 4, What Is Religion? |
| 4852-28330-0012 | Arthur Piantadosi (LibriVox reader 4852) | Mr. Wicker's Window (Version 2), 21 - Chapter 21 |
| 5442-32873-0019 | oneiros81 (LibriVox reader 5442) | Wylder's Hand, 18 - Mark Wylder's Slave |
| 8461-278226-0003 | Allie Cingi (LibriVox reader 8461) | Henry Dunbar, A Discovery At The Luxembourg |
| 3764-168671-0015 | Gabrielle Lambrick (LibriVox reader 3764) | Miserables Vol. 2, Bk 08 Ch 05: It Is Not Necessary to Be Drunk... |
| 4198-61336-0009 | Examinfo (LibriVox reader 4198) | Myths of Babylonia and Assyria, 23 - Chapter 19: Assyria's Age of Splendour (Part 1) |
| 3997-182399-0013 | Sophia Choi (LibriVox reader 3997) | Mother West Wind 'Why' Stories, 12 - Why There Is a Black Head in the Buzzard Family |
| 3538-163624-0006 | Wyndelyn (LibriVox reader 3538) | Red Fairy Book, 37 - The Story of Sigurd |
| 6070-63485-0006 | Saab (LibriVox reader 6070) | Mysteries of Paris - Volume 1, Chapter 07 - "Your Money or your Life" |
| 3764-168670-0054 | Gabrielle Lambrick (LibriVox reader 3764) | Miserables Vol. 2, Bk 08 Ch 04: In Which Jean Valjean Has Quite the Air... |
| 3331-159605-0016 | Peggy (LibriVox reader 3331) | Old-Fashioned Girl (version 2), Nipped in the Bud |
| 1998-29454-0026 | Sonja (LibriVox reader 1998) | Harding's Luck, 02 - Tinkler and the Moonflower Part 2 |
| 8280-266249-0047 | AlaynaMay (LibriVox reader 8280) | Elsie's Motherhood, Chapter Twenty-Three |
| 6432-63722-0046 | Ditchdog (LibriVox reader 6432) | Diamond Cross Mystery, No Alimony |
| 4198-12281-0003 | Examinfo (LibriVox reader 4198) | Gargantua and Pantagruel, Book I, Chapter 1.XXVII.How a monk of Seville saved the close of the abbey from being ransacked by the enemy |
| 2033-164915-0015 | Filippo Gioachin (LibriVox reader 2033) | Book of A Thousand Nights and a Night (Arabian Nights), Volume 02, Seventy-fifth Night, the Seventy-sixth Night |
| 7902-96591-0013 | Kyle Van DeGlast (LibriVox reader 7902) | Cutlass and Cudgel, Chapter 12 |
| 5484-24317-0033 | Nastassia (LibriVox reader 5484) | Arachne, Book 2, Chapter 7 |
| 2609-169640-0016 | Ian Hatley (LibriVox reader 2609) | Great Pirate Stories, 03 - The Malay Proas |
| 5764-299665-0056 | Herman Roskams (LibriVox reader 5764) | Works Of Robert G. Ingersoll, Volume 4, What Is Religion? |
| 6432-63723-0016 | Ditchdog (LibriVox reader 6432) | Diamond Cross Mystery, The Odd Coin |
| 4198-61336-0014 | Examinfo (LibriVox reader 4198) | Myths of Babylonia and Assyria, 23 - Chapter 19: Assyria's Age of Splendour (Part 1) |
| 8131-117016-0020 | Christian Alexander (LibriVox reader 8131) | Police Your Planet, 04 Captain Murdoch |
| 8131-117016-0040 | Christian Alexander (LibriVox reader 8131) | Police Your Planet, 04 Captain Murdoch |
| 7018-75788-0019 | FSharp (LibriVox reader 7018) | Book of A Thousand Nights and a Night (Arabian Nights), Volume 06, 08 - Five Hundred and Fifty-eighth Night to Five Hundred and Sixtieth Night |
| 6128-63241-0002 | Isabelle Brasme (LibriVox reader 6128) | Bostonians, Vol. 1 & 2, Book 1, Chapter 2 |
| 7902-96591-0002 | Kyle Van DeGlast (LibriVox reader 7902) | Cutlass and Cudgel, Chapter 12 |
| 367-130732-0014 | Kathleen Dang (LibriVox reader 367) | Bohemian San Francisco, Lobsters and Lobsters/recipe, King of Shell Fish/recipe, Lobster In Miniature/recipe |
| 2414-128291-0010 | Ashwin Jain (LibriVox reader 2414) | Thus Spake Zarathustra: A Book for All and None, Part 4: LXVIII. The Voluntary Beggar |
| 533-131562-0008 | Ana Simao (LibriVox reader 533) | Tenant of Wildfell Hall, Chapter XL |
| 6432-63723-0001 | Ditchdog (LibriVox reader 6432) | Diamond Cross Mystery, The Odd Coin |
| 7975-280063-0005 | William A Crenshaw (LibriVox reader 7975) | Story of Cole Younger, by Himself, 07 - Lone Jack |
| 8280-266249-0027 | AlaynaMay (LibriVox reader 8280) | Elsie's Motherhood, Chapter Twenty-Three |
| 4294-14317-0011 | Jessamy Gloor (LibriVox reader 4294) | Autobiography of Benvenuto Cellini Vol 2, Ch 63-66: |
| 5764-299665-0029 | Herman Roskams (LibriVox reader 5764) | Works Of Robert G. Ingersoll, Volume 4, What Is Religion? |
| 8188-274364-0007 | Matthew Calvin (LibriVox reader 8188) | History of England from the Invasion of Julius Caesar to the Revolution of 1688, Volume 1E, Chapter 54, part 4 |
| 5764-299665-0038 | Herman Roskams (LibriVox reader 5764) | Works Of Robert G. Ingersoll, Volume 4, What Is Religion? |
| 1688-142285-0034 | winam (LibriVox reader 1688) | North and South, Chapter 11 |
| 6128-63244-0013 | Isabelle Brasme (LibriVox reader 6128) | Bostonians, Vol. 1 & 2, Book 1, Chapter 5 |
| 2609-157645-0005 | Ian Hatley (LibriVox reader 2609) | Social History of Smoking, Smoking in Church |
| 3997-180297-0014 | Sophia Choi (LibriVox reader 3997) | Camille, 15 - Chapter 15 |
| 7105-2340-0013 | jennycbnyn (LibriVox reader 7105) | Toys of Peace, The Seven Cream Jugs |
