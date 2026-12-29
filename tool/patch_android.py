"""Run after `flutter create`: sets the app name, internet access and the link-opening query."""
import re
from pathlib import Path

m = Path('android/app/src/main/AndroidManifest.xml')
s = m.read_text()
if 'android.permission.INTERNET' not in s:
    s = s.replace('<application', '<uses-permission android:name="android.permission.INTERNET"/>\n    <application', 1)
s = re.sub(r'android:label="[^"]*"', 'android:label="X-ray Lens"', s, count=1)
if 'android.intent.action.VIEW' not in s:
    q = ('<intent><action android:name="android.intent.action.VIEW"/>'
         '<data android:scheme="https"/></intent>')
    if '<queries>' in s:
        s = s.replace('<queries>', '<queries>\n        ' + q, 1)
    else:
        s = s.replace('</manifest>', '    <queries>' + q + '</queries>\n</manifest>', 1)
m.write_text(s)
print(s)
