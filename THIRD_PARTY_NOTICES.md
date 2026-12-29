# 使っている部品とモデル

全文は `licenses` フォルダーにあります。

## エンジン（voice_engine.exe）に組み込んでいるもの

| 名前 | ライセンス | 全文 |
|---|---|---|
| [irodori-cpu](https://github.com/nyosegawa/irodori-cpu)（commit a267361） Copyright 2026 Sakasegawa | Apache-2.0 | `irodori-cpu-Apache-2.0.txt` |
| mingw-w64 の実行時ライブラリ（winpthreads を含む） | ZPL-2.1、MIT ほか | `mingw-w64.txt` |
| GCC の実行時ライブラリ（libgcc、libstdc++） | GPL-3.0 と GCC Runtime Library Exception 3.1 | `gcc-runtime-exception.txt` |

irodori-cpu は、Windowsで動くように変更しています。変更した内容は `voice-engine/src/patches/windows.patch` です。

## 初回に Hugging Face からダウンロードするもの（この配布物には入っていません）

| 名前 | 作者 | ライセンス |
|---|---|---|
| [Irodori-TTS-v5-Small-PDD-2step](https://huggingface.co/dena-ai/Irodori-TTS-v5-Small-PDD-2step) | DeNA（元のモデルは [Aratako](https://huggingface.co/Aratako/Irodori-TTS-v5-Small)） | MIT |
| [Semantic-DACVAE-Japanese-32dim](https://huggingface.co/Aratako/Semantic-DACVAE-Japanese-32dim) | Aratako（元は Meta の [dacvae-watermarked](https://huggingface.co/facebook/dacvae-watermarked)、Apache-2.0） | MIT |
| [Distilled-Decoder](https://huggingface.co/dena-ai/Semantic-DACVAE-Japanese-32dim-Distilled-Decoder) | DeNA | MIT |
| 上の3つをまとめた [GGUF 版](https://huggingface.co/sakasegawa/Irodori-TTS-v5-Small-PDD-2step-GGUF) | sakasegawa | MIT |
| [Irodori-TTS-v5-Small-MF の GGUF 版](https://huggingface.co/sakasegawa/Irodori-TTS-v5-Small-MF-GGUF)（「クリア」を使うときだけ） | Aratako、sakasegawa | MIT |

モデルの配布元は、ライセンスのほかに、本人の同意のない声のまねと、偽情報や人をだます音声を作ることを禁じています。

## 付属の声（voices フォルダー）

30種すべて、[Irodori-TTS-v5-Small](https://huggingface.co/Aratako/Irodori-TTS-v5-Small)（MIT、`irodori-tts-MIT.txt`）に年代や声質の説明文を渡して作った合成音声から、このエンジン用に変換したものです。実在の人の録音は使っていません。
