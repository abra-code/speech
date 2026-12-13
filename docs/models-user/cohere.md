# Cohere Transcribe 2.0

Cohere's Transcribe 2.0, covering 14 languages: English, French, German, Italian, Spanish, Portuguese, Greek, Dutch, Polish, Chinese, Japanese, Korean, Vietnamese and Arabic. The most accurate model measured here in Polish, German, Spanish and French, by a wide margin, and in Chinese by a small one. It is level with the best in English, and fast enough that an hour of audio takes about a minute and a half.

| | |
| --- | --- |
| **Best for** | The most accurate transcription in its 14 languages |
| **Speed** | 40 to 56 times real time, so an hour takes about a minute and a half; the nano version 100 to 130 times |
| **Memory** | 2.6 GB, or 0.7 GB for the nano version |
| **Live typing** | No |
| **Subtitles** | Yes |

## Word Error Rate (WER)

Word error rate (WER) is the share of words you would have to fix, so lower is better. Read sentences come from the [FLEURS](https://huggingface.co/datasets/google/fleurs) dataset, English audiobooks from the [LibriSpeech](https://openslr.org/12/) test-clean split; your own recordings can differ.

| | Cohere | Cohere nano | Built into macOS |
| --- | --- | --- | --- |
| English | 3.7% | 4.7% | 8.0% |
| English audiobooks | 1.7% | 2.0% | 2.3% |
| Polish | 2.8% | 5.8% | 13.2% |
| German | 2.7% | 4.0% | 6.5% |
| Spanish | 2.3% | 2.9% | 4.6% |
| French | 3.3% | 5.0% | 7.5% |

Chinese is written without spaces between words, so for Chinese the share of characters you would have to fix counts instead: 6.8% for Cohere, 8.8% for Cohere nano and 9.0% for the engine built into macOS.

## Choosing

**Pick it if** you want the fewest errors in one of its languages, including for subtitles. The nano version is the pick for a Mac with 8 GB of memory: on read sentences in the European languages it still makes a third to more than half fewer errors than macOS's own engine. In Chinese nano is only level with macOS.

**Skip it if** your language is not on its list, or you want words to appear as you speak.

**Worth knowing**

- **It writes numbers as digits** - "$250,000", not "two hundred fifty thousand dollars". That is what most people want, but the scores above count each such number as errors, so its real accuracy is a little better than the table shows.
- It detects the language itself, so you do not have to set one.
- In English it is level with Qwen3-ASR, the previous best, and about three and a half times faster. On clear audiobooks IBM's Granite Speech models are slightly more accurate.
- In Chinese it is just ahead of Qwen3-ASR, the previous best, and about three times faster.
- Italian, Portuguese, Greek, Dutch, Japanese, Korean, Vietnamese and Arabic are on its list but not measured here yet.
- Long recordings are split at quiet points automatically.
