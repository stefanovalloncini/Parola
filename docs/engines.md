# Speech engines

Parola runs four speech engines. Each one declares what it supports, and `parola engines list` prints the same table from the code.

| Engine | Models | Translate to English | Prompt | Word timings | Speaker labels |
|---|---|---|---|---|---|
| WhisperKit | Whisper, from `tiny` to `large-v3` and `large-v3_turbo`, in Core ML | yes | yes | yes | yes |
| Parakeet, through FluidAudio | Parakeet TDT Ultra, a further-trained NVIDIA Parakeet TDT 0.6B v3, in 25 European languages | no | no | yes | yes |
| Apple Speech | The speech recognizer in macOS 26 | no | no | yes | yes |
| Cohere Transcribe, through FluidAudio | Cohere Transcribe 2.0 Nano, 14 languages, for files and finished recordings only | no | no | yes | yes |

Whisper, Parakeet and Cohere models download on first use. Parakeet v3 keeps working where it is already downloaded; new downloads get Ultra. Apple Speech downloads nothing inside Parola: macOS installs its language assets itself.

## A model of your own

A WhisperKit model folder of your own, such as a fine-tuned Whisper converted to Core ML, can be added with Add Model… in Settings ▸ Local Models or with `parola models add <folder>`. The folder needs `MelSpectrogram.mlmodelc`, `AudioEncoder.mlmodelc` and `TextDecoder.mlmodelc`, and the model's `tokenizer.json` and `tokenizer_config.json` unless Parola already has the tokenizer of that Whisper size from a model it downloaded. Parola copies the folder into `Added Models` in the models folder, lists it under Added by you in every model list and never goes online for it. Removing it moves the folder to the Trash.
