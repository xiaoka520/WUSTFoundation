# WUST 轨迹日志查看器

独立的 macOS 15+ 本机诊断工具，不属于 WUSTFoundation 库产品。

“空间轨迹”统一按速度着色：慢绿、快红，附速度图例；紫点表示当前回放位置。无需再切换单独的空间速度视图。

完整使用方式、数据含义和构建说明统一放在[项目手册：本机轨迹查看器](../../Documentation/Manual.md#development)。

```sh
Tools/SliderLogViewer/build-app.sh
```

然后打开 `Tools/SliderLogViewer/dist/WUSTLogViewer.app`，选择诊断文件夹或拖入 `.log`／`.json`。文件在本机解析，不上传。产物使用本机临时签名，未公证。
