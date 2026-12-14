"""Verify native APK copying and split archives with the same Java implementation."""
import os
from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
java_home = Path(os.environ.get('JAVA_HOME', root.parent / '.tooling/jdk/jdk-21.0.13.1+2/Contents/Home'))
source = root / 'android/app/src/main/java/cn/neighborsend/neighbor_send/AppArchiveWriter.java'
harness = r'''
import java.io.*;
import java.nio.file.*;
import java.util.*;
import java.util.zip.*;
import cn.neighborsend.neighbor_send.AppArchiveWriter;
public class ArchiveVerification {
  public static void main(String[] args) throws Exception {
    File root = new File(args[0]);
    byte[] original = new byte[1048576];
    new Random(42).nextBytes(original);
    File base = new File(root, "original.apk");
    Files.write(base.toPath(), original);
    File single = new File(root, "shared.apk");
    AppArchiveWriter.write(single, List.of(base), "");
    if (!Arrays.equals(original, Files.readAllBytes(single.toPath()))) throw new AssertionError("APK modified");
    File split = new File(root, "config.apk");
    Files.write(split.toPath(), new byte[] {1,2,3,4});
    File bundle = new File(root, "complete.zip");
    AppArchiveWriter.write(bundle, List.of(base, split), "split installer required");
    try (ZipFile zip = new ZipFile(bundle)) {
      if (zip.size() != 3) throw new AssertionError("Unexpected archive contents");
      if (!Arrays.equals(original, zip.getInputStream(zip.getEntry("base.apk")).readAllBytes())) throw new AssertionError("Base APK changed");
      if (!Arrays.equals(new byte[]{1,2,3,4}, zip.getInputStream(zip.getEntry("split_001.apk")).readAllBytes())) throw new AssertionError("Split missing");
    }
    Thread.sleep(2100); // Cross the ZIP timestamp resolution boundary.
    File repeated = new File(root, "repeated.zip");
    AppArchiveWriter.write(repeated, List.of(base, split), "split installer required");
    if (!Arrays.equals(Files.readAllBytes(bundle.toPath()), Files.readAllBytes(repeated.toPath()))) throw new AssertionError("Repeated export breaks resume identity");
    File broken = new File(root, "broken.zip");
    try { AppArchiveWriter.write(broken, List.of(base,new File(root,"missing.apk")), ""); throw new AssertionError("Expected error"); }
    catch (IOException expected) { if (broken.exists() || new File(broken+".partial").exists()) throw new AssertionError("Partial left behind"); }
    try { AppArchiveWriter.write(single,List.of(split),""); throw new AssertionError("Overwrote file"); }
    catch (IOException expected) { if (!Arrays.equals(original,Files.readAllBytes(single.toPath()))) throw new AssertionError("Existing file changed"); }
    System.out.println("Native archive checks passed: exact APK bytes, complete split bundle, failed-copy cleanup, no overwrite.");
  }
}
'''
with tempfile.TemporaryDirectory(prefix='neighborsend-archive-') as work:
    path = Path(work)
    file = path / 'ArchiveVerification.java'
    file.write_text(harness)
    subprocess.run([str(java_home/'bin/javac'), '-d', work, str(source), str(file)], check=True)
    subprocess.run([str(java_home/'bin/java'), '-cp', work, 'ArchiveVerification', work], check=True)
