### `bazel run //:android_pin` refuses a login in the address of a Maven repository

**Who is affected:** Android apps with a repository in a Gradle file whose address holds a login:
`https://user:password@...`, a query such as `?token=...`, or `dl.cloudsmith.io` with its token in the path. A pin
that exists goes on building; the next run of `bazel run //:android_pin` stops and names the repository.

**The password is in your repository:** the pin took over the address as it was, so the login is in
`android_model.json` and in the history of the repository. Change the password or the token on the server; a new pin
alone does not take it out of the history. A key in the path is known for `dl.cloudsmith.io` only: for any other
server, look at `repositories` in `android_model.json` yourself.

**Before / after:** the login leaves the address, and Gradle gets it from the environment or from
`~/.gradle/gradle.properties`:

```kotlin
maven { url = uri("https://user:password@maven.example.com/releases") }  // before

maven {                                                                  // after
    url = uri("https://maven.example.com/releases")
    credentials {
        username = providers.environmentVariable("MAVEN_USER").get()
        password = providers.environmentVariable("MAVEN_PASSWORD").get()
    }
}
```

**What to do:** change the Gradle file as above, give the same login to Bazel with a credential helper in `.bazelrc`,
and pin again:

```
common --credential_helper=maven.example.com=%workspace%/tools/maven_credentials
```

[Private repositories](https://github.com/SimpleSoftwareOrg/ai_rules_dart/blob/main/rules_flutter/docs/android-model.md#private-repositories)
says what the helper is and has the link to one that takes the token from the environment. A login in `~/.netrc`
works too.
