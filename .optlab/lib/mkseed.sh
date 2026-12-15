# mkseed.sh (env O W HEAD L BT): the seed APK, made from the APK and the seed that fd_main's first start used.
mkseed() {  # the seed APK, made from the APK and the seed fd_main's first start used
  cd "$W"; local apk seed u=/tmp/seed-u.apk a=/tmp/seed-a.apk s=/tmp/seed.apk t
  apk=$(grep -o -- '--use-application-binary [^ ]*' "$O/devloop-fd_main.log" | tail -1 | cut -d' ' -f2); seed="$W/.dart_tool/flutter_dev/seed.dill"
  ls -l "$apk" "$seed"
  python3 "$L/repack.py" "$apk" "$seed" "$u"
  t=$(date +%s.%N); "$BT/zipalign" -P 16 -f 4 "$u" "$a"; echo "zipalign: $(python3 -c "print(f'{$(date +%s.%N) - $t:.2f}')") s"
  t=$(date +%s.%N)
  "$BT/apksigner" sign --ks "$HEAD/rules_flutter/flutter/private/android_model/debug.keystore" --ks-pass pass:android --key-pass pass:android \
    --ks-key-alias androiddebugkey --out "$s" "$a"
  echo "apksigner sign (a fresh JVM): $(python3 -c "print(f'{$(date +%s.%N) - $t:.2f}')") s"
  "$BT/apksigner" verify --print-certs "$s" | head -3; "$BT/apksigner" verify --verbose "$apk" | grep -i "verified using" | head -4
  ls -l "$s"
}
mkseed
