version=$(head -n 5 pubspec.yaml | tail -n 1 | cut -d ' ' -f 2)

case "$(uname -m)" in
  aarch64|arm64) arch=arm64 ;;
  *) arch=x64 ;;
esac

flutter build linux --release -t lib/src/main.dart \
&& mkdir ~/Desktop/JHenTai_${version} \
&& cp -r build/linux/${arch}/release/bundle/* ~/Desktop/JHenTai_${version}/ \
&& { [ "${JH_EDITION:-full}" = "lite" ] || bash scripts/fetch_mihomo.sh linux "${arch}" ~/Desktop/JHenTai_${version}/; } \
&& cd ~/Desktop \
&& zip -ro JHenTai_${version}.zip JHenTai_${version} \
&& rm -rf ~/Desktop/JHenTai_${version}
