# GigaAM Multilingual v2

GigaAM Multilingual v2, covering 21 languages: Russian, English, Kazakh, Kyrgyz, Uzbek, Belarusian, French, Spanish, Bashkir, Georgian, Armenian, Romanian, Turkmen, Azerbaijani, Tajik, German, Italian, Dutch, Polish, Portuguese and Tatar. Accurate and very fast: about 100 times real time, so an hour takes well under a minute.

| | |
| --- | --- |
| **Best for** | Fast, accurate transcription of long recordings in its 21 languages |
| **Speed** | 84 to 100 times real time, so an hour takes about 40 seconds |
| **Memory** | 1.1 GB |
| **Live typing** | No |
| **Subtitles** | Yes |

## Word Error Rate (WER)

Word error rate (WER) is the share of words you would have to fix, so lower is better. Measured on read speech in the [FLEURS](https://huggingface.co/datasets/google/fleurs) dataset; your own recordings can differ.

| | GigaAM | Built into macOS |
| --- | --- | --- |
| English | 5.2% | 8.0% |
| Polish | 4.6% | 13.2% |
| German | 3.9% | 6.5% |
| Spanish | 2.9% | 4.6% |
| French | 4.6% | 7.5% |

## Choosing

**Pick it if** you have a lot of audio in one of its languages and want it transcribed quickly and accurately, with subtitles.

**Skip it if** you want the very fewest errors and can wait a little longer - Cohere Transcribe 2.0 is more accurate in all five languages measured, at about half the speed - or you need live typing. For English, Parakeet Unified is more accurate and twice as fast.

**Worth knowing**

- **You must tell it the language.** It cannot detect one, and Speech refuses to run it without a language set.
- English is not its strength: on clear audiobooks macOS's own engine makes slightly fewer errors.
- Most of its list is not measured here yet: Russian, and the Central Asian and Caucasian languages among others.
- Long recordings are split at quiet points automatically.
