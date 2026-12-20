# Nemotron Unified

NVIDIA's model for 25 European languages, built for live typing as well as files. Words appear 2 to 4 seconds after you speak them, where the other accurate live models keep the screen empty for about 12 seconds or more.

| | |
| --- | --- |
| **Best for** | Live typing in European languages |
| **Speed** | 125 to 180 times real time on files, so an hour takes well under a minute |
| **Memory** | 0.7 GB, up to 1.3 GB for the largest version |
| **Download** | 0.5 to 0.75 GB per version, 1.2 GB for the largest |
| **Live typing** | Yes - words appear within 2 to 4 seconds |
| **Subtitles** | Yes |

## Languages

Bulgarian, Croatian, Czech, Danish, Dutch, English, Estonian, Finnish, French, German, Greek, Hungarian, Italian, Latvian, Lithuanian, Maltese, Polish, Portuguese, Romanian, Russian, Slovak, Slovenian, Spanish, Swedish and Ukrainian.

## Word Error Rate (WER)

Word error rate (WER) is the share of words you would have to fix, so lower is better. Live figures come from about a minute of continuous speech per passage, played in real time, from the [FLEURS](https://huggingface.co/datasets/google/fleurs) dataset; your own recordings can differ.

| Live | Nemotron Unified | Best other live model | Built into macOS |
| --- | --- | --- | --- |
| Polish | 9.7% | 10.4% (Parakeet v3) | 18.1% |
| German | 6.9% | 6.1% (Parakeet v3) | 10.7% |
| Spanish | 5.2% | 4.3% (macOS) | 4.3% |
| French | 10.0% | 8.1% (macOS) | 8.1% |
| First words appear | 2 to 4 seconds | 12 to 13 seconds | 12 seconds; 2 in Polish |

In English, on minute-long audiobook passages from [LibriSpeech](https://openslr.org/12/), its quickest version makes 1.8% errors and shows words in 1.5 seconds, level with the English-only Parakeet Unified. The transcriber built into macOS makes 3.0% and takes 4 seconds.

On finished recordings of read sentences, and on [LibriSpeech](https://openslr.org/12/) audiobooks:

| Files | Nemotron Unified | Built into macOS |
| --- | --- | --- |
| English | 5.4% | 8.0% |
| Polish | 7.4% | 13.2% |
| German | 5.5% | 6.5% |
| Spanish | 3.5% | 4.6% |
| French | 6.5% | 7.5% |
| Audiobooks | 2.0% | 2.3% |

## Choosing

**Pick it if** you want words on screen while you talk in a European language. In Polish it is the most accurate live model here; in German, Spanish and French it gives up at most two points to the best live model and shows text 8 to 9 seconds sooner. In English it is as accurate as the best English-only live model.

**Skip it for recordings.** For a file you already have, Cohere Transcribe 2.0 makes far fewer errors in its 14 languages, and its nano version is more accurate in all five languages measured in about the same memory. In English, Parakeet Unified is a little more accurate and faster.

**Worth knowing**

- Four versions work live. The Q8_0 version is the most accurate in the European languages measured, and its finished text stays closest behind you, for about 0.3 GB more memory. The three streaming versions differ in how long they wait before showing text: in European languages the one that waits longest is the most accurate and the quickest shows text about a second sooner; in English the quickest is also the most accurate. Each is a separate download.
- Set the language if you know it. Without one the model works out the language itself, but that is not measured here, and changing the language loads the model again, which takes a few seconds.
- In French, live sessions sometimes lose the last few words of a recording.
- Only English, Polish, German, Spanish and French are measured here so far.
