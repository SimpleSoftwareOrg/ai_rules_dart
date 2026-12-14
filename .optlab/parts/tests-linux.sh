# Covering end-to-end tests of the Linux prototypes, all of them together.
source <(grep '^t() ' "$ROOT/.optlab/parts/tests-android.sh"); r=0
t e2e/linux_example //... || r=1
t e2e/integration_linux //... || r=1
t e2e/integration_linux -c dbg //... || r=1
exit $r
