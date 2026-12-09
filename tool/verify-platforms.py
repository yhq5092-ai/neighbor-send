"""Check native configuration without claiming a native executable was built."""
from pathlib import Path
import plistlib
import xml.etree.ElementTree as ET

root = Path(__file__).resolve().parents[1]
for filename in ['DebugProfile.entitlements', 'Release.entitlements']:
    config = plistlib.loads((root/'macos/Runner'/filename).read_bytes())
    assert config['com.apple.security.files.user-selected.read-write'] is True
    assert config['com.apple.security.network.server'] is True
    assert config['com.apple.security.network.client'] is True
    assert config['com.apple.security.app-sandbox'] is False
info = plistlib.loads((root/'macos/Runner/Info.plist').read_bytes())
assert info['NSLocalNetworkUsageDescription']
assert info['CFBundleDisplayName'] == '邻传'
ET.parse(root/'macos/Runner/Base.lproj/MainMenu.xib')
manifest = ET.parse(root/'android/app/src/main/AndroidManifest.xml')
android = '{http://schemas.android.com/apk/res/android}'
assert manifest.find('application').get(android+'usesCleartextTraffic') == 'true'
permissions = {element.get(android+'name') for element in manifest.findall('uses-permission')}
assert 'android.permission.INTERNET' in permissions
print('macOS and Android platform configurations are valid; native build and device tests remain separate.')
