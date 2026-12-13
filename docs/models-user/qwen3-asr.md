# Qwen3-ASR

Alibaba's Qwen3-ASR, which pairs a speech model with a language model. The most accurate Mandarin Chinese measured here and close to the best English, but the most uneven across languages - which is why the language you work in decides whether it is the right choice.

| | |
| --- | --- |
| **Best for** | Mandarin Chinese, where accuracy matters more than speed |
| **Speed** | 10 to 16 times real time, so an hour takes four to six minutes |
| **Memory** | 2.6 GB, or 1.3 GB for the smaller model |
| **Live typing** | No |
| **Subtitles** | No - it produces no timestamps |

## Word Error Rate (WER)

Word error rate (WER) is the share of words you would have to fix, so lower is better. Measured on read speech in the [FLEURS](https://huggingface.co/datasets/google/fleurs) dataset; your own recordings can differ.

| | Qwen3-ASR | Built into macOS |
| --- | --- | --- |
| English | 3.7% | 8.0% |
| German | 4.1% | 6.5% |
| Polish | 12.2% | 13.2% |

In Mandarin Chinese, counted by characters rather than words, it makes 7.2% errors against macOS's 9.0%.

**Being on the list is not the same as being good at it.** Its languages spread further apart than any other model measured here: strong German at one end, and at the other a score that barely improves on what macOS already does for free. Check the language you care about in the table above rather than trusting the list.

## Choosing

**Pick it if** you transcribe Mandarin Chinese and want the fewest errors measured, and a few minutes per hour of audio is acceptable. In English, Cohere Transcribe 2.0 is now level with it and three and a half times faster; in German Cohere is clearly more accurate and three times faster. Cohere also covers Chinese but has not been measured in it yet.

**Skip it if** your language is one of its weaker ones, you need subtitles, or your Mac has 8 GB of memory - the accurate version alone wants 2.6 GB, a third of it.

**Worth knowing**

- A smaller version is offered at two-thirds of the memory. It costs half a point in English and several points in the languages it is already weakest at.
- No timestamps, so no subtitle files.
- Its makers publish it as strong on difficult audio - accents, background noise, people talking over each other. These measurements are all clear read speech and cannot show that, so it may do better on hard recordings than the table suggests.
