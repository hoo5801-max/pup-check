"""flutter create 가 만든 AndroidManifest.xml 에 권한·앱 이름·TTS 설정을 넣는다."""
import re
import sys

path = sys.argv[1] if len(sys.argv) > 1 else "android/app/src/main/AndroidManifest.xml"
with open(path, encoding="utf-8") as f:
    xml = f.read()

perms = [
    '<uses-permission android:name="android.permission.INTERNET"/>',
    '<uses-permission android:name="android.permission.CAMERA"/>',
    '<uses-permission android:name="android.permission.VIBRATE"/>',
]
missing = [p for p in perms if p not in xml]
if missing:
    xml = xml.replace("<application", "\n    ".join(missing) + "\n    <application", 1)

xml = re.sub(r'android:label="[^"]*"', 'android:label="PUP 체크"', xml, count=1)

tts_query = '<intent><action android:name="android.intent.action.TTS_SERVICE"/></intent>'
if tts_query not in xml:
    xml = xml.replace("</manifest>", "    <queries>\n        " + tts_query + "\n    </queries>\n</manifest>")

with open(path, "w", encoding="utf-8") as f:
    f.write(xml)
print("manifest patched")
