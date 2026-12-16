Thinpad 模板工程
---------------

工程包含示例代码和所有引脚约束，可以直接编译。

代码中包含中文注释，编码为 utf-8，在 Windows 版 Vivado 下可能出现乱码问题。
请用别的代码编辑器打开文件，并将编码改为 GBK。

## CPU 回归测试（exam 分支）

拉取本分支后，在包含 `thinpad_top.xpr` 的工程根目录运行以下命令。需要 Python 3.9+、Verilator 5、Make 和 C++ 编译器。

```sh
python3 regression.py
```

默认依次测试 Lite 和 Full，分别有 26 项和 28 项。macOS 也可以双击 `回归测试.command`。常规回归可离线运行，无需初始化 `tools` 子模块。

只测 Lite 可运行 `python3 regression.py --mode lite`。脚本只在临时副本中切换配置，提交前请核对工程中的 `COD68_EXAM_LITE` 开关。

只测四类新增单元可运行 `python3 regression.py --extensions`。两版各跑 9 项，包含通过监控程序 V1 下载并执行 19 条扩展指令。

[回归说明和 70 条指令清单](regression/README.md) · [新增单元与故障复现](regression/extensions.md) · [自定义题目测试](新指令自测.md)
