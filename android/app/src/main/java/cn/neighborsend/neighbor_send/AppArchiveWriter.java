package cn.neighborsend.neighbor_send;

import java.io.*;
import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.zip.ZipEntry;
import java.util.zip.ZipOutputStream;

/** Copies original APK bytes; no decoding, resigning, or user-data access. */
public final class AppArchiveWriter {
    private AppArchiveWriter() {}
    private static void copy(File source, OutputStream output) throws IOException {
        if (!source.isFile() || !source.canRead()) throw new IOException("无法读取安装包");
        try (InputStream input = new FileInputStream(source)) {
            byte[] buffer = new byte[65536];
            int count;
            while ((count = input.read(buffer)) != -1) output.write(buffer, 0, count);
        }
    }
    public static void write(File target, List<File> apks, String instructions) throws IOException {
        if (apks.isEmpty() || target.exists()) throw new IOException("安装包列表为空或目标已存在");
        File partial = new File(target.getPath() + ".partial");
        try {
            if (apks.size() == 1) {
                try (OutputStream output = new BufferedOutputStream(new FileOutputStream(partial))) { copy(apks.get(0), output); }
            } else {
                try (ZipOutputStream zip = new ZipOutputStream(new BufferedOutputStream(new FileOutputStream(partial)))) {
                    zip.setLevel(0); // APKs are already compressed; preserve every byte.
                    for (int i = 0; i < apks.size(); i++) {
                        String name = i == 0 ? "base.apk" : String.format(java.util.Locale.ROOT, "split_%03d.apk", i);
                        ZipEntry entry = new ZipEntry(name);
                        entry.setTime(0L); // Stable bytes when exporting the same installed app again.
                        zip.putNextEntry(entry);
                        copy(apks.get(i), zip);
                        zip.closeEntry();
                    }
                    ZipEntry instructionsEntry = new ZipEntry("安装说明.txt");
                    instructionsEntry.setTime(0L);
                    zip.putNextEntry(instructionsEntry);
                    zip.write(instructions.getBytes(StandardCharsets.UTF_8));
                    zip.closeEntry();
                }
            }
            if (!partial.renameTo(target)) throw new IOException("安装包保存失败");
        } finally { if (partial.exists()) partial.delete(); }
    }
}
