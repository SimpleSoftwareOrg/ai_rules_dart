### Android: `noCompress` covers every file whose name ends in the entry

**Who is affected:** an Android app whose Gradle file sets `androidResources.noCompress` (`aaptOptions` in old
files), if it has files whose names end in an entry without a dot before it, or if it adds entries for one variant
in `androidComponents`.

**Before / after:** what `noCompress += "model"` does to a file in the APK. Now it is what Gradle does:

| File | Before | Now |
|---|---|---|
| `x.model` | stored | stored |
| `x.supermodel`, `mymodel` | compressed | stored |
| a file for which only `androidComponents { onVariants { ... } }` has an entry | compressed | stored, after a new pin |

A stored file takes its full size, so the APK can become larger. A pin written again can name more entries than
before.

**What to do:** nothing, if you want the APK that Gradle makes. Pin again (`bazel run //:android_pin`) when a variant
has entries of its own. To keep `x.supermodel` compressed, write the entry with its dot: `noCompress += ".model"`.
