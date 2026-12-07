"""Bundle reproducible source and coursework documents; exclude local SDKs/caches."""
from pathlib import Path
from zipfile import ZipFile, ZIP_DEFLATED

root = Path(__file__).resolve().parents[1]
out = root / 'dist' / 'neighbor-send-source.zip'
out.parent.mkdir(exist_ok=True)
blocked = {'.dart_tool', 'build', 'dist', '.verification', '.idea', '.git', '__pycache__', '.gradle', '.cxx', 'ephemeral', 'Pods', 'DerivedData', 'xcuserdata', '.swiftpm', '.kotlin'}
with ZipFile(out, 'w', ZIP_DEFLATED) as archive:
    for path in sorted(root.rglob('*')):
        relative = path.relative_to(root)
        if not path.is_file() or blocked.intersection(relative.parts):
            continue
        if path.name in {'local.properties', 'key.properties', '.DS_Store'} or path.suffix in {'.iml', '.jks'} or path.name.startswith('.flutter-plugins'):
            continue
        archive.write(path, str(Path('neighbor-send') / relative))
print(out)
