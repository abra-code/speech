# Nemotron Unified

NVIDIA's model for 25 European languages, built for live typing as well as files. Words appear 2 to 4 seconds after you speak them, where the other accurate live models keep the screen empty for about 12 seconds or more.

| | |
| --- | --- |
| **Best for** | Live typing in European languages |
| **Speed** | 130 to 180 times real time on files, so an hour takes well under a minute |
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
| Polish | 9.8% | 10.4% (Parakeet v3) | 18.1% |
| German | 7.2% | 6.1% (Parakeet v3) | 10.7% |
| Spanish | 5.2% | 4.3% (macOS) | 4.3% |
| French | 10.7% | 8.1% (macOS) | 8.1% |
| First words appear | 2 to 4 seconds | 12 to 13 seconds | 12 seconds; 2 in Polish |

On finished recordings of read sentences, and on [LibriSpeech](https://openslr.org/12/) audiobooks:

| Files | Nemotron Unified | Built into macOS |
| --- | --- | --- |
| English | 5.4% | 8.0% |
| Polish | 7.3% | 13.2% |
| German | 5.5% | 6.5% |
| Spanish | 3.5% | 4.6% |
| French | 6.5% | 7.5% |
| Audiobooks | 2.0% | 2.3% |

## Choosing

**Pick it if** you want words on screen while you talk in a European language. In Polish it is the most accurate live model here; in German, Spanish and French it gives up one to three points to the best live model and shows text 8 to 9 seconds sooner.

**Skip it for recordings.** For a file you already have, Cohere Transcribe 2.0 makes far fewer errors in its 14 languages, and its nano version is more accurate in all five languages measured in about the same memory. In English, Parakeet Unified is a little more accurate and faster.

**Worth knowing**

- Three live versions differ in how long they wait before showing text. The one that waits longest is the most accurate; the quickest shows text about a second sooner. Each is a separate download.
- Set the language if you know it. Without one the model works out the language itself, but that is not measured here, and changing the language loads the model again, which takes a few seconds.
- In French, live sessions sometimes lose the last few words of a recording.
- Only English, Polish, German, Spanish and French are measured here so far.
