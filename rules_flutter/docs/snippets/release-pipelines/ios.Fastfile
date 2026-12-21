# ios/fastlane/Fastfile — status: not tested
platform :ios do
  desc "Prepare certificates/profiles before Bazel, then upload Bazel-built IPA"
  lane :fetch_signing do
    app_store_connect_api_key(
      key_id: ENV.fetch("ASC_KEY_ID"),
      issuer_id: ENV.fetch("ASC_ISSUER_ID"),
      key_content: ENV.fetch("ASC_KEY_P8"),
    )
    match(
      type: "appstore",
      readonly: true,
    )
  end

  lane :deploy_testflight do
    app_store_connect_api_key(
      key_id: ENV.fetch("ASC_KEY_ID"),
      issuer_id: ENV.fetch("ASC_ISSUER_ID"),
      key_content: ENV.fetch("ASC_KEY_P8"),
    )
    upload_to_testflight(
      ipa: "../bazel-bin/my_app_ios_release.ipa",
      skip_waiting_for_build_processing: true,
    )
  end
end
