package buildtools;

import org.objectweb.asm.ClassReader;
import org.objectweb.asm.ClassVisitor;
import org.objectweb.asm.ClassWriter;
import org.objectweb.asm.commons.ClassRemapper;
import org.objectweb.asm.commons.Remapper;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.InputStream;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.Enumeration;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.TreeMap;
import java.util.stream.Stream;
import java.util.zip.ZipEntry;
import java.util.zip.ZipFile;
import java.util.zip.ZipOutputStream;

/**
 * 构建期工具：把第三方 jar 里的类搬到本模组的私有包前缀下，再合进 mod jar。
 *
 * <p>为什么必须搬：NeoForge / Forge 把每个 mod jar 当成一个 JPMS 自动模块（模块名取自 jar 文件名），
 * 并把这个 jar 里的<b>所有包</b>都 export 出去。如果两个 mod 各自自带同一个库，两个模块就会
 * export 同一个包，模块层在启动最早期直接解析失败：</p>
 *
 * <pre>
 * java.lang.module.ResolutionException: Modules schematicsinternet and com.twelvemonkeys.imageio.core
 *   export package com.twelvemonkeys.imageio.color to module fabric_api_base
 * </pre>
 *
 * <p>典型触发者就是 TwelveMonkeys：本模组自带 3.10.1 解码 WebP，而 YACL（Fragmentum 的依赖）
 * 自带 3.12.0。把 jar 塞进 {@code META-INF/jarjar} 当依赖声明也没用 —— FML 会把 jarjar 的
 * jar 一并算进本 mod 的模块，照样 export 同一个包（实测如此）。唯一稳的做法是让类名不与上游库
 * 相撞，也就是重定位（shade relocate）。</p>
 *
 * <p>用法（build.ps1 调用）：</p>
 * <pre>
 * java -cp asm.jar;asm-commons.jar;build\tools buildtools.JarShade \
 *      &lt;libsDir&gt; &lt;classesDir&gt; &lt;outputJar&gt; &lt;fromPrefix&gt; &lt;toPrefix&gt;
 * </pre>
 */
public final class JarShade {

    private static final String SERVICES = "META-INF/services/";
    private static final String CLASS_SUFFIX = ".class";

    private JarShade() {
    }

    public static void main(String[] args) throws Exception {
        if (args.length < 5) {
            System.err.println("用法: JarShade <libsDir> <classesDir> <outputJar> <fromPrefix> <toPrefix>");
            System.err.println("  前缀用斜杠或点分隔均可，例: com.twelvemonkeys -> dev.cmsbp.shaded.twelvemonkeys");
            System.exit(2);
        }
        Path libsDir = Paths.get(args[0]);
        Path classesDir = Paths.get(args[1]);
        Path output = Paths.get(args[2]);
        String from = normalize(args[3]);
        String to = normalize(args[4]);

        if (!Files.isDirectory(libsDir)) {
            fail("库目录不存在: " + libsDir);
        }
        if (!Files.isDirectory(classesDir)) {
            fail("classes 目录不存在: " + classesDir);
        }

        List<Path> libs = new ArrayList<>();
        try (Stream<Path> s = Files.list(libsDir)) {
            s.filter(p -> p.getFileName().toString().toLowerCase().endsWith(".jar")).sorted().forEach(libs::add);
        }
        if (libs.isEmpty()) {
            fail("库目录里没有 jar: " + libsDir);
        }

        Remapper remapper = prefixRemapper(from, to);

        // 先全部收进一个有序表：同名条目只留一份（class 优先于资源），SPI 注册表按行合并
        Map<String, byte[]> out = new LinkedHashMap<>();
        int ownCount = 0;
        int shadedCount = 0;

        // ---- 1. 本模组自己的 class 与资源（按路径排序，保证产物可复现）
        Map<String, Path> own = new TreeMap<>();
        try (Stream<Path> s = Files.walk(classesDir)) {
            s.filter(Files::isRegularFile).forEach(p ->
                    own.put(classesDir.relativize(p).toString().replace('\\', '/'), p));
        }
        for (Map.Entry<String, Path> e : own.entrySet()) {
            String name = e.getKey();
            if (name.startsWith("META-INF/jarjar")) {
                continue;   // 旧 jarjar 方案残留，一律不要
            }
            if (name.startsWith(SERVICES) && out.containsKey(name)) {
                // 自己目录里可能已有同名 SPI（旧构建合并过），改成合并而不是覆盖
                out.put(name, concat(out.get(name), Files.readAllBytes(e.getValue())));
                continue;
            }
            out.put(name, Files.readAllBytes(e.getValue()));
            if (name.endsWith(CLASS_SUFFIX)) {
                ownCount++;
            }
        }

        // ---- 2. 第三方 jar：class 重定位，SPI 注册表改写后合并，其余资源按需保留
        for (Path lib : libs) {
            try (ZipFile zip = new ZipFile(lib.toFile())) {
                Enumeration<? extends ZipEntry> en = zip.entries();
                while (en.hasMoreElements()) {
                    ZipEntry ze = en.nextElement();
                    String name = ze.getName();
                    if (ze.isDirectory()) {
                        continue;
                    }
                    if (name.startsWith("META-INF/")) {
                        // SPI 注册表要留（内容是类名，得改写）；MANIFEST/pom/签名一律丢
                        if (name.startsWith(SERVICES) && !name.endsWith("/")) {
                            String body = new String(readAll(zip.getInputStream(ze)), StandardCharsets.UTF_8);
                            byte[] svc = rewriteServices(body, from, to);
                            out.put(name, out.containsKey(name) ? concat(out.get(name), svc) : svc);
                        }
                        continue;
                    }
                    if (name.endsWith(CLASS_SUFFIX)) {
                        byte[] shaded = remapClass(readAll(zip.getInputStream(ze)), remapper);
                        out.put(relocate(name, from, to), shaded);
                        shadedCount++;
                        continue;
                    }
                    out.putIfAbsent(relocate(name, from, to), readAll(zip.getInputStream(ze)));
                }
            }
        }

        Files.createDirectories(output.toAbsolutePath().getParent());
        Files.deleteIfExists(output);
        try (ZipOutputStream zos = new ZipOutputStream(Files.newOutputStream(output))) {
            for (Map.Entry<String, byte[]> e : out.entrySet()) {
                put(zos, e.getKey(), e.getValue());
            }
        }

        long size = Files.size(output);
        System.out.println("JarShade: 重定位 " + shadedCount + " 个类（" + from + " -> " + to + "），自有 "
                + ownCount + " 个类，条目合计 " + out.size() + "；输出 "
                + output.getFileName() + "（" + (size / 1024) + " KB）");
    }

    /** 前缀重映射：{@code from} 下的所有类/包搬到 {@code to} 下，其它一律不动。 */
    private static Remapper prefixRemapper(String from, String to) {
        return new Remapper() {
            @Override
            public String map(String internalName) {
                if (internalName.equals(from)) {
                    return to;
                }
                if (internalName.startsWith(from + "/")) {
                    return to + internalName.substring(from.length());
                }
                return internalName;
            }

            @Override
            public String mapPackageName(String name) {
                if (name.equals(from) || name.startsWith(from + "/")) {
                    return to + name.substring(from.length());
                }
                return name;
            }
        };
    }

    /** 把 {@code com/twelvemonkeys/imageio/core/X.class} 变成 {@code dev/cmsbp/shaded/.../X.class}。 */
    private static String relocate(String path, String from, String to) {
        if (path.startsWith(from + "/")) {
            return to + path.substring(from.length());
        }
        // 不在前缀下的东西也塞进 to 里，避免任何包名外泄
        return to + "/_ext/" + path;
    }

    /** 改写 SPI 注册表里的全限定类名。 */
    private static byte[] rewriteServices(String body, String from, String to) {
        String dottedFrom = from.replace('/', '.');
        String dottedTo = to.replace('/', '.');
        StringBuilder sb = new StringBuilder();
        for (String line : body.split("\\R")) {
            String t = line.trim();
            if (t.isEmpty() || t.startsWith("#")) {
                continue;
            }
            if (t.startsWith(dottedFrom)) {
                t = dottedTo + t.substring(dottedFrom.length());
            }
            sb.append(t).append('\n');
        }
        return sb.toString().getBytes(StandardCharsets.UTF_8);
    }

    private static byte[] concat(byte[] a, byte[] b) {
        byte[] r = new byte[a.length + b.length];
        System.arraycopy(a, 0, r, 0, a.length);
        System.arraycopy(b, 0, r, a.length, b.length);
        return r;
    }

    private static byte[] remapClass(byte[] original, Remapper remapper) {
        ClassReader cr = new ClassReader(original);
        ClassWriter cw = new ClassWriter(0);
        ClassVisitor cv = new ClassRemapper(cw, remapper);
        cr.accept(cv, 0);
        return cw.toByteArray();
    }

    private static void put(ZipOutputStream zos, String name, byte[] data) throws IOException {
        ZipEntry e = new ZipEntry(name);
        e.setTime(0L);   // 固定时间戳 → 同样的输入产出同样的 jar（可复现构建）
        zos.putNextEntry(e);
        zos.write(data);
        zos.closeEntry();
    }

    private static byte[] readAll(InputStream in) throws IOException {
        try (InputStream i = in) {
            ByteArrayOutputStream bo = new ByteArrayOutputStream();
            byte[] buf = new byte[8192];
            int n;
            while ((n = i.read(buf)) > 0) {
                bo.write(buf, 0, n);
            }
            return bo.toByteArray();
        }
    }

    private static String normalize(String p) {
        String s = p.replace('.', '/').replace('\\', '/');
        while (s.endsWith("/")) {
            s = s.substring(0, s.length() - 1);
        }
        return s;
    }

    private static void fail(String message) {
        System.err.println(message);
        System.exit(1);
    }
}