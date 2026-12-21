# android/fastlane/Fastfile — status: not tested
platform :android do
  desc "Upload Bazel-signed AAB and R8 mapping to Google Play internal track"
  lane :deploy_internal do
    upload_to_play_store(
      track: "internal",
      aab: "../build/app/outputs/bundle/release/app-release.aab",
      mapping: "../bazel-bin/app_release_r8/mapping.txt",
      json_key: ENV.fetch("GOOGLE_PLAY_JSON_KEY_PATH"),
    )
  end
end
