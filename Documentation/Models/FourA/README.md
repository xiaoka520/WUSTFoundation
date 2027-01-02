# FourA 模型来源

来源：https://huggingface.co/FengXi520/Four-Character-CAPTCHA-CNN-A/tree/a0c36b15b325dddfd203bdad35f650ea003b708d

使用仓库原始 `FourA.mlpackage`，未修改权重。模型页标记许可为 AGPL-3.0，原文随附于 LICENSE；网络定义与训练配置随附。模型页提供原始 PyTorch 检查点。

SHA-256：
- `Data/com.apple.CoreML/model.mlmodel`: `cc25e747957306e05d01e1b495fa19c606876fc5983b8e7c20ede2be1d31bdee`
- `Data/com.apple.CoreML/weights/weight.bin`: `3863d1263299de289351c57f071590fe46ee702484a8aaca9f4643b5e48e9769`

watchOS 预编译：`xcrun coremlc compile FourA.mlpackage OUTPUT_DIRECTORY`，将输出的 FourA.mlmodelc 以 CampusCardCaptcha.mlmodelc 名称放入 WUSTCardResources。
