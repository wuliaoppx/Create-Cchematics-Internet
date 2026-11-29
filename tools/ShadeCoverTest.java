import javax.imageio.ImageIO;
import java.awt.image.BufferedImage;
import java.io.ByteArrayInputStream;
import java.nio.file.Files;
import java.nio.file.Path;

/**
 * 只验证「合进 mod jar 的 WebP 解码器还能被 ImageIO 发现并解码」。
 *
 * <p>比 {@link CoverTest} 更轻：不碰 {@code NativeImage}（那需要 MC 的 blaze3d 类），
 * 这样离线在 1.20.1 / 1.21.1 两个 jar 上都跑得起来。重定位之后的 SPI 注册表
 * （{@code META-INF/services/javax.imageio.spi.ImageReaderSpi}）写的是搬过包名的新类名，
 * 这个测试就是它的回归用例。</p>
 *
 * <p>用法：{@code java -cp mod.jar;build/covertest2 ShadeCoverTest [图片路径]}</p>
 */
public final class ShadeCoverTest {

    public static void main(String[] args) throws Exception {
        System.out.println("ImageIO 的 WebP Reader：");
        ImageIO.getImageReadersByFormatName("webp")
                .forEachRemaining(r -> System.out.println("  " + r.getClass().getName()));

        if (args.length == 0) {
            System.out.println("用法: ShadeCoverTest <webp 文件>");
            System.exit(2);
        }
        byte[] data = Files.readAllBytes(Path.of(args[0]));
        BufferedImage bi = ImageIO.read(new ByteArrayInputStream(data));
        if (bi == null) {
            System.out.println("!! 解码失败（重定位后 SPI 没生效？）");
            System.exit(1);
        }
        System.out.println("解码成功：" + bi.getWidth() + "x" + bi.getHeight()
                + " 首像素=" + Integer.toHexString(bi.getRGB(0, 0)));
    }
}