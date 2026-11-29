修复与自带 TwelveMonkeys 的模组共存时**启动即崩**的问题（issue #1）。

## 修了什么

NeoForge / Forge 会把每个 mod jar 当成一个 JPMS 自动模块（模块名取自 jar 文件名），并把 jar 里的
**所有包** export 出去。本模组从 0.1.0 起把 6 个 twelvemonkeys jar **解包摊平**进自己的 jar 根目录，
于是 `com.twelvemonkeys.*` 变成了 `schematicsinternet` 模块导出的包。只要有别的模组也自带
TwelveMonkeys，两个模块就会 export 同一个包，模块层在建层阶段（比任何模组代码都早）直接失败：

```
java.lang.module.ResolutionException: Modules schematicsinternet and
  com.twelvemonkeys.imageio.core export package com.twelvemonkeys.imageio.color to module …
```

实测的触发组合：**YACL（Yet Another Config Lib）** 以 jarjar 形式自带 TwelveMonkeys 3.12.0，
而 [Fragmentum](https://github.com/ObscuriaLithium/Fragmentum) 依赖 YACL；
和 [CreateBetterFPS](https://github.com/MoePus/CreateBetterFPS) 同装即崩（两版都能复现）。

把 jar 改塞进 `META-INF/jarjar` 当依赖声明**不能**绕过——FML 会把 jarjar 里的 jar 一并算进本 mod
的模块，照样 export 同一个包（实测如此）。

所以 0.1.1 改为**重定位**（relocate）：构建期用 ASM（`tools/JarShade.java`）把
`com.twelvemonkeys.**` 搬到 `dev.cmsbp.shaded.twelvemonkeys.**`，同时改写
`META-INF/services` 里的 SPI 注册表。包名不再相撞，ImageIO 仍能正常发现解码器，封面图照常显示。

## 验证方式

在 1.21.1（NeoForge 21.1.268 / Java 21）与 1.20.1（Forge 47.4.29 / Java 17）两个实例里，
各装 Create + CreateBetterFPS + Fragmentum + YACL 跑真实客户端启动：

| | 0.1.0 | 0.1.1 |
|---|---|---|
| 1.21.1 | `ResolutionException`，启动失败 | 正常加载，`schematicsinternet 0.1.1 loaded` |
| 1.20.1 | `ResolutionException`，启动失败 | 正常加载，`schematicsinternet 0.1.1 loaded` |

只装我们 + YACL、不装我们的 jar 时一切正常 —— 说明冲突确实由「两份 TwelveMonkeys 各自被
export」引起，而不是 YACL 本身有问题。

另外新增回归测试 `build.ps1 -ShadeTest`：直接对**打包后的 jar** 跑一次真实 WebP 解码，
不开游戏就能发现「重定位把 SPI 弄丢了」这类退步。

## 构建可移植

- `build.ps1` / `build1201.ps1` 不再写死 `D:\mc\...`：支持 `-McDir` / `-Instance`，
  不传就自动在 `%APPDATA%\.minecraft`、`~\.minecraft`、`D:\mc\.minecraft` 里找带对应版本的实例。
- `build1201.ps1` 的 CyberGoggles 变成可选（只影响重映射的继承链宽度）。
- 修正 1.20.1 侧 `mods.toml` 里 Create 的依赖区间（原写 `[0.5.1,)`，实际要 6.0.8）。

## 下载

| 游戏版本 | 加载器 | 文件 |
|---|---|---|
| 1.21.1 | NeoForge 21.1+ | `schematicsinternet-1.21.1-0.1.1.jar` |
| 1.20.1 | Forge 47.4+ | `schematicsinternet-1.20.1-0.1.1.jar` |

**必须同时安装机械动力（Create）**：1.21.1 需要 Create 6.0.10+，1.20.1 需要 Create 6.0.8。
纯客户端模组，服务器端不需要安装。

## SHA256

```
1DCBF3AA0E1F92194213DB824B904521622FBF7BCB13F26F6DBC7DEC7A540993  schematicsinternet-1.21.1-0.1.1.jar
A903F8C72477F7E950DEB247D95590FAECB481A181F493C416B6C828FF674FB8  schematicsinternet-1.20.1-0.1.1.jar
```

## 已知限制

- 只做了机械动力图纸桌的集成，没有做独立物品或方块。
- 站点登录后的私有内容不支持。
- 1.21.1 的 3D 预览依赖可选模组 Cyber Goggles；没装时用自绘俯视缩略图替代。

---

## English

Fixes the startup crash when another mod also bundles TwelveMonkeys (issue #1).

Minecraft mod jars are loaded as JPMS automatic modules that export **every** package inside them.
0.1.0 flattened six TwelveMonkeys jars into the mod jar root, so `com.twelvemonkeys.*` became a package
exported by `schematicsinternet`. Any other mod shipping TwelveMonkeys then triggers
`ResolutionException: … export package …` before mod code even runs. 0.1.1 relocates those classes to
`dev.cmsbp.shaded.twelvemonkeys.**` with ASM at build time (rewriting the `META-INF/services` SPI
registry), so the package names no longer collide.

Reproduced and verified with Create + CreateBetterFPS + Fragmentum + YACL on both 1.21.1 (NeoForge,
Java 21) and 1.20.1 (Forge, Java 17): 0.1.0 crashes at module resolution, 0.1.1 loads normally.
`build.ps1 -ShadeTest` now runs a real WebP decode against the packaged jar so this cannot regress
silently.

Build scripts no longer hardcode paths (`-McDir` / `-Instance`, plus auto-discovery).