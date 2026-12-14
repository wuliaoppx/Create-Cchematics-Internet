## 机械动力：蓝图互联网 0.1.2

这个版本在构建和发布时检查最终 JAR，拦截会与 YACL 内置的 TwelveMonkeys 冲突的旧打包产物。两版继续将 WebP 解码器打包在独立命名空间内，可与 YACL 共存。

如果启动日志报 `ResolutionException`，并同时提到 `schematicsinternet` 和 `com.twelvemonkeys`，请移除实例里的 0.1.0，再安装对应游戏版本的新版。

| Minecraft | 加载器 | JAR |
| --- | --- | --- |
| 1.20.1 | Forge | `schematicsinternet-1.20.1-0.1.2.jar` |
| 1.21.1 | NeoForge | `schematicsinternet-1.21.1-0.1.2.jar` |

## English

Build and release checks now reject JARs that expose the original TwelveMonkeys packages or register unrelocated ImageIO providers. Both builds retain the relocated WebP decoder for compatibility with YACL. If your log reports a `ResolutionException` involving `schematicsinternet` and `com.twelvemonkeys`, remove 0.1.0 from the instance and install the matching build above.

## SHA-256

```text
E57D80180EAB2BB6AE33340CA92DBE46D0564AA2EA4E42B194FF28FF32E22D12  schematicsinternet-1.20.1-0.1.2.jar
4C923AEA2BC2165BD00B6E895180DF3FCB49818FD64E9789A6F6667FA38EE8EA  schematicsinternet-1.21.1-0.1.2.jar
```
