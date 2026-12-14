import javax.imageio.ImageIO;
import javax.imageio.ImageReader;
import javax.imageio.stream.MemoryCacheImageInputStream;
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
        if (args.length != 1) {
            throw new IllegalArgumentException("用法: ShadeCoverTest <webp 文件>");
        }
        var readers = ImageIO.getImageReadersByFormatName("webp");
        while (readers.hasNext()) {
            ImageReader reader = readers.next();
            if (reader.getClass().getName().equals("dev.cmsbp.shaded.twelvemonkeys.imageio.plugins.webp.WebPImageReader")) {
                decode(reader, Path.of(args[0]));
                return;
            }
            reader.dispose();
        }
        throw new IllegalStateException("ImageIO 未发现重定位后的 WebP 解码器");
    }

    private static void decode(ImageReader reader, Path image) throws Exception {
        byte[] data = Files.readAllBytes(image);
        try (var input = new MemoryCacheImageInputStream(new ByteArrayInputStream(data))) {
            reader.setInput(input);
            BufferedImage bi = reader.read(0);
            System.out.println(reader.getClass().getName() + " 解码成功：" + bi.getWidth() + "x" + bi.getHeight()
                    + " 首像素=" + Integer.toHexString(bi.getRGB(0, 0)));
        } finally {
            reader.dispose();
        }
    }
}
