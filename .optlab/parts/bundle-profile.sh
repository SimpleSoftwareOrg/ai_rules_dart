# Where RdfBundle (11.9 s in a clean release build) spends its time: the same action as a fresh JVM as today, and as a warm worker; a sample of its stacks.
cd /tmp/exec; OB="$(readlink /tmp/exec/external)"; OB="${OB%/external}"
JAVA=$(ls -d "$OB"/external/*remotejdk25_linux/bin/java "$OB"/external/*remotejdk*25*/bin/java 2>/dev/null | head -1)
for P in $(grep -lx bundle $(find bazel-out/ -name "*.params" -size -200k) | head -1) $(grep -lxE "nativesymbols|nativedir" $(find bazel-out/ -name "*.params" -size -200k) | head -1); do n=$(head -1 "$P"); mkdir -p "/tmp/o/$n"
  awk -v d="/tmp/o/$n" 'p{n=split($0,a,"/"); $0=d"/"NR"-"a[n]; p=0} /^--out/{p=1} {print}' "$P" > "/tmp/$n.params"
  for i in 1 2 3; do t=$(date +%s.%N); "$JAVA" -Xshare:auto -XX:TieredStopAtLevel=1 -XX:+UseSerialGC -cp /tmp/A.jar rules_flutter.android.AndroidTool "@/tmp/$n.params"; echo "$n, a fresh JVM (C1, serial GC): $(echo "$(date +%s.%N)-$t" | bc) s" | sum; done
  "$JAVA" -Xshare:auto -XX:+UseParallelGC -Xss4m -XX:StartFlightRecording=filename=/tmp/$n.jfr,settings=profile -cp /tmp/A.jar rules_flutter.android.AndroidTool --persistent_worker < <(for i in 1 2 3 4; do echo "{\"arguments\": [\"@/tmp/$n.params\"]}"; done) | while read -r l; do echo "$n warm worker, answer at $(date +%s.%N | cut -c6-14): $(echo "$l" | cut -c1-80)"; done | sum
  "$(dirname "$JAVA")/jfr" view --width 160 hot-methods /tmp/$n.jfr 2>&1 | head -30 | sum || true
done
