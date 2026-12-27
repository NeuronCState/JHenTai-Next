version=$(head -n 5 pubspec.yaml | tail -n 1 | cut -d ' ' -f 2)

flutter build windows -t lib/src/main.dart \
&& cp -r build/windows/x64/runner/Release/ ~/Desktop/JHenTai_${version}_windows/ \
&& { [ "${JH_EDITION:-full}" = "lite" ] || bash scripts/fetch_mihomo.sh windows x64 ~/Desktop/JHenTai_${version}_windows/; } \
&& cd ~/Desktop \
&& zip -ro JHenTai_${version}_windows.zip JHenTai_${version}_windows \
&& rm -rf JHenTai_${version}_windows
