# 第三方许可说明

Esora 在本地计算提示词的词元数。以下词表从各项目公开发布的文件转换而来，保留原项目的许可。文件位于 `assets/tokenizers/`，格式为经过 raw DEFLATE 压缩的 UTF-8 JSON。

| 文件 | 来源 | 许可 | 转换方式 |
| --- | --- | --- | --- |
| `clip_tokenizer.def` | [OpenAI CLIP](https://github.com/openai/CLIP/blob/main/clip/bpe_simple_vocab_16e6.txt.gz) | [MIT](CLIP-MIT.txt) | 解压并保留版本行和前 48,894 条合并规则，写入 `text` 字段。 |
| `t5_tokenizer.def` | [Google T5](https://huggingface.co/google-t5/t5-small/blob/main/tokenizer.json) | [Apache-2.0](Apache-2.0.txt) | 提取 Unigram 词表、分数和未知词编号。 |
| `qwen35_tokenizer.def` | [Qwen3.5](https://huggingface.co/Qwen/Qwen3.5-0.8B/blob/main/tokenizer.json) | [Apache-2.0](Apache-2.0.txt) | 合并普通词和特殊词，将合并规则拆成词对，转换分词正则以适配 Dart。 |

Windows 发布包内的 `data/flutter_assets/NOTICES.Z` 还包含 Flutter 汇总的依赖许可声明。
