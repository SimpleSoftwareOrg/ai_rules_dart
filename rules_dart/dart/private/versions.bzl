"""Dart SDK release versions and their SHA-256 checksums per platform, and semver comparison.

The semver helpers sit here, above the generated tables, because this leaf is
loadable from every layer. `update_cross_sdk_versions` keeps everything
before the end of `TOOL_VERSIONS` verbatim.
"""

visibility(["//dart/..."])

# Sentinel prepended to the prerelease segment list. `1` beats `0` so stable
# versions (which carry `(1,)`) sort after their prerelease counterparts.
_STABLE_SENTINEL = (1,)
_PRERELEASE_SENTINEL = (0,)

# Prerelease segments always parse as 3-tuples: (is_string_flag, int_value,
# string_value). Numeric segments are `(0, N, "")`; identifier segments
# are `(1, 0, ID)`. Per semver, numeric < identifier; within each kind,
# natural ordering applies.
_EMPTY_PRE = ()

def parse_semver(version):
    """Parses a semver string into a comparable tuple.

    Follows semver spec: major.minor.patch[-prerelease][+buildmeta].
    A version without prerelease is greater than the same version with one
    (e.g., `1.0.0` > `1.0.0-dev.1`). Build metadata (`+N` / `+sha.123`) is
    stripped before comparison, matching semver precedence rules.

    Both the stable and prerelease paths return a 5-tuple:

        (major, minor, patch, kind_sentinel, prerelease_segments)

    where `kind_sentinel` is `(1,)` for stable versions and `(0,)` for
    prereleases, and `prerelease_segments` is a (possibly empty) tuple of
    3-tuples encoding each prerelease segment. This shape comparison is
    consistent regardless of whether either operand has a prerelease, so
    `semver_gt("1.0.0", "1.0.0-dev.1")` returns cleanly without raising a
    type mismatch.

    Args:
        version: A semver string like `1.9.1`, `2.0.0-dev.1`, or `3.0.0+4`.

    Returns:
        A tuple that can be compared with `>`, `<`, or `==` to other
        `parse_semver` results.
    """
    release, _, pre = version.partition("-")

    # Build metadata is ignored for precedence; strip before parsing.
    release, _, _ = release.partition("+")
    parts = release.split(".")
    nums = tuple([int(p) for p in parts])

    if not pre:
        return nums + (_STABLE_SENTINEL, _EMPTY_PRE)

    pre_segments = []
    for seg in pre.split("."):
        if seg.isdigit():
            pre_segments.append((0, int(seg), ""))
        else:
            pre_segments.append((1, 0, seg))
    return nums + (_PRERELEASE_SENTINEL, tuple(pre_segments))

def semver_gt(a, b):
    """Compares two semver strings.

    Args:
      a: The semver string on the left of the comparison.
      b: The semver string on the right of the comparison.

    Returns:
      True if `a` is a higher version than `b`, with a prerelease ordering below its release.
    """
    return parse_semver(a) > parse_semver(b)

TOOL_VERSIONS = {
    "3.14.5": {
        "macos-arm64": "d2d889b38065b497a713ec766c88c73e2f057a3f47b0217b003e3aadcecbb57f",
        "macos-x64": "3a5bac17aa214cbfa33a0a8ece6152c81a17c39ecb92e1c783c852f6f66fde3c",
        "linux-x64": "a3adc63537fd9b84a3cc53bd3efff002f9360afb73ca9da6c43e1295e1b1051c",
        "linux-arm64": "7558b59d3e4c1155a18227a57cbeef7d03169037cb56c08a7e09dca0b80bf8f5",
        "windows-x64": "179396a62dfd606ee357569587fd7a19fdb37a97470394fde0c2130059ad1449",
    },
    "3.14.4": {
        "macos-arm64": "8f90ada4add20fd8adcccc5655b69f8034429de824f56610d9dc1293ff322f51",
        "macos-x64": "98a3bd08841337bba469b362f9051f65355bbd82031cbcc7000fccaf4b9c4a56",
        "linux-x64": "182f6749b1e8c5e3dd7befbed531e0ef99b63f6880b4caba99f6719b503d5070",
        "linux-arm64": "be4cb7cfdcd6902e470ce964ade174194a6f5bbdff6eab4fc3fe163343088e40",
        "windows-x64": "b57628aae2e7c0a98c158365fab4d1dd48be9c1000aae15913d3d577c7bee7f2",
    },
    "3.14.3": {
        "macos-arm64": "882db27e5f76ab2f7a40dee36884543bd6a5a26bf85d355387ff25ab74ee7844",
        "macos-x64": "13bc4393aa43429b98ba55aad0733bd4d71f2229d3e5db4b9c00988d312e62f5",
        "linux-x64": "648ebde962aab334099dcb5f9bbbce7c58e7b89a343ae8b28290c9723bfabe02",
        "linux-arm64": "d461797668f5445d28ef31f2d500ad851498ddef75a180cb3deca5e7a2df6e9a",
        "windows-x64": "a8928d3f81fe5cb6eb5ef6769a9576b944f5ae0d5a25245d31c1e53dde58c12a",
    },
    "3.14.2": {
        "macos-arm64": "2d8893eacca70a7bdfdad82be71de5b8a36db6fbd2f05fd04011f4c7b7162679",
        "macos-x64": "eb37b6d684a37c605f9483439fc05c16197f8a16d2c746ba11e1b5ac8d3b5dba",
        "linux-x64": "0cd47a07ebb8dc45d97ad8451448c08db545441005b4592773441e58640acd61",
        "linux-arm64": "f650677bdd7686bf8bc56932b57e21983a570f327a3c089a24a3e8a62b22eb53",
        "windows-x64": "8b30218b7fa0c138c86b10b2d235cf10d1cfddd78470bc28e27cea3b793c9ad5",
    },
    "3.14.1": {
        "macos-arm64": "b670699f921bf307c3f2754b56349863ee9b2878661bcd446b50b90296e11311",
        "macos-x64": "3d440c968d4c1bb21c6d57eb1e3e364cea687899daef46b7cc99f07d328caaae",
        "linux-x64": "759bed01e0aeb50e1a0b0a19474ba5c80c6087ce1d37b3214e475c81a44430e8",
        "linux-arm64": "c6e5581d478ac43ecf7d7028798b1bd10aef509f5e351184c755ec7eeeb1bea9",
        "windows-x64": "fb2550f71e3408f2a69ff6ee29573f341991a927f8bc9ad0601dd3c9b19945c8",
    },
    "3.14.0": {
        "macos-arm64": "84ce7e50f18a724d6a29b33af5c4a16b160e9fb64622e12d575b3c9e3420509b",
        "macos-x64": "91fff6ade4d81e02a4b568a6f5bfa037756fbfa1cc911c998e006b166547c05f",
        "linux-x64": "90f7fd75fe21e16437778df882f280910d9bbd4809c90024f21de82435dded1d",
        "linux-arm64": "2bb9a19418ced8d9f5cc9e7faa2dcbbc7dc93882b287b8cd8db859efa191c888",
        "windows-x64": "9364024364325137b0db4cbfd36b178dd76ade7ec2f496846fc1e7e5bea6a681",
    },
    "3.13.7": {
        "macos-arm64": "9f972ee1e1139cb4f845f35c7c77bef269dd2ec727b239fb17a2ebcb66d0fb2f",
        "macos-x64": "44caf063178ac7680060fe14c2247532c652874d38f1016bf45cf475c86e44b5",
        "linux-x64": "eb99aed266efbcb615c6ae21c12f52cfe935b9f208bccc5fea7f64c21e867229",
        "linux-arm64": "887cbb763bc4a1d6f3d7c34a6ea08f0f05211807abf98c06d6e4263907ccac1a",
        "windows-x64": "3b31d9f90b27861f29842d378f39f98ce9e60910042334f950ef5702f174fb81",
    },
    "3.13.5": {
        "macos-arm64": "9dfe7d6f2558816c2a978aff6c80e8a4509c6cb726c0702a616c64d286f60e88",
        "macos-x64": "15aaffcc5c6aebcf5e907f721671a9f03cdc5e0b95affa59a9d8291fb2972421",
        "linux-x64": "ea864bc64df30a6b8bdf30b2e32550f7717d9a890de8f40293aeabb924fe232b",
        "linux-arm64": "19a731647c3ed55058ee46dde00330150e6a8729bb6121b4a31e86084c8a3e6d",
        "windows-x64": "aed8e4a8932ce8fa18ea32f990e43b4a1c9390a4c73777ab6fdf77fc9f4524d1",
    },
    "3.12.2": {
        "macos-arm64": "cd8753928e77b6b665bd70dce0e64b4ec6d2e2fde141d6409bb716c8ac1f1c0a",
        "macos-x64": "38199f56fe22f2235e76799191d5b9516e360369c61b6ba4411398d5d5920bab",
        "linux-x64": "28e47b44cf075f36771046c068bb0d174201cf9c7608744aed1cc23204299c2d",
        "linux-arm64": "f82c83ece7d168047550dfd4a664e4071ac7c488bddb72dc43102c22d7e0b518",
        "windows-x64": "77fd96c823ed09a85e58209a2c5f16b0fc02e5ed4f3e3d46fddf4be763d498d6",
    },
}

# SHA256 checksums for cross-compilation gen_snapshot binaries,
# keyed by SDK version and `<exec_platform>_<target_platform>`.
# Refresh with: bazel run //dart/private/tools:update_cross_sdk_versions
CROSS_GEN_SNAPSHOT_VERSIONS = {
    "3.14.5": {
        "linux-arm64_linux-arm": "65310add15b40420e71c58df3db10e3391306a5835c155480dc9760d5baab4da",
        "linux-arm64_linux-riscv64": "330751549f55f9ea02ffe94c9dbaf7ff12246abfc4badad47afdd15bf6be3211",
        "linux-arm64_linux-x64": "371c145cb116d0c6dfee72b38ea8772b03b218583105166348964b4441cefa9f",
        "linux-x64_linux-arm": "87841de6de83374147ab6c0fb1974253d11a23a6731906ecf3e47667745f7292",
        "linux-x64_linux-arm64": "78adc5e87d60f107c7e7e3c34cee9fbbfcabf4e103564b336da5ac1067e20899",
        "linux-x64_linux-riscv64": "0b481598f564b16dc1248d2ff7bce170911fb79bc83587cbeb4a95f139bc2329",
        "macos-arm64_linux-arm": "79147880901a9332b93dc97508f2f395dc289f74d75409c2ca6ef72f01d8b389",
        "macos-arm64_linux-arm64": "05d22eea66ca439c017e3c87e512939eadc77ac35a0d5c94f0a66dd07ccdf7e3",
        "macos-arm64_linux-riscv64": "3e42bbb45f757e87d3f8cab90910adea8d406a9413a7f2d7e8a086ae56e5f82f",
        "macos-arm64_linux-x64": "a5f9d7e65714b4c8f3e9b7b1228851fe8c0e323727c491a695e72d6405d3c168",
        "macos-x64_linux-arm": "3d25646707ea162f12c2e8d94b7039bb0996d20b134ab8baa8922f7165c043db",
        "macos-x64_linux-arm64": "3d3e403251b9ba8bacd2db5092b3e755b53891a47da7aec051dbee84cfe1204b",
        "macos-x64_linux-riscv64": "9d665eed4387f9a9a73681b569cd013809d0ea0c9d0a7e7d7dcf310af62a3f42",
        "macos-x64_linux-x64": "e260d3a06a7cdb484f823c0fd62b6e605585bd410b5f4ae9d98e497794501929",
        "windows-x64_linux-arm": "8dbd322ab5f52c9207af0a663335aed365c68dc76a26fe9ca2337c43bf298b98",
        "windows-x64_linux-arm64": "a44e2db7c973edbab8b2862559789355f057a758d78f50129fc58bca60a425c6",
        "windows-x64_linux-riscv64": "308ba03aee1cc3ee568f67ade2691ac1285cdb28eaaa04546e4101618aeb8b28",
        "windows-x64_linux-x64": "ec5e65d47b2d2b6359c3e353cd11523b3d4068b72168671bda54060215bbe008",
    },
    "3.14.4": {
        "linux-arm64_linux-arm": "9cda7e999fa274a654717e78656a6a61ac63666fc48473543bdef4f30132b044",
        "linux-arm64_linux-riscv64": "2f052960060a78e58c7f3a9ee45479e778e36b0832435bc4031325ec8911abd7",
        "linux-arm64_linux-x64": "5a24e71165caa52083294fe872544934eea39679ef0c446b111309dfb033cdac",
        "linux-x64_linux-arm": "0911e4ed1c9e489fbcd3aba665fda40f4b6b8f4f1c359afa4c5c3799f50344ba",
        "linux-x64_linux-arm64": "5254fc24e96787f1e6269ab7ff0bc37184b6432313cf50b0dceae54909aa1fd4",
        "linux-x64_linux-riscv64": "f61b5acc138043bf8a86fe1b015f2706a02552754ce898066ce6a3fdcdbdefa6",
        "macos-arm64_linux-arm": "340690a300376d83267a66a6e20f1e70c04e786c8d6c4419e993878ad5bfbb3e",
        "macos-arm64_linux-arm64": "36b83ade94754e7d6a2989abfbd48eedda5778e7a7fd980d318617f354f84f7a",
        "macos-arm64_linux-riscv64": "df6be8ba6613dbed5340d51d650957d5c9ddd12de69a0f6a84834c46ac628d4e",
        "macos-arm64_linux-x64": "29f1befd5660a2403a2cf86061144eb71bd5829ca9f76e5b5cd874336028680e",
        "macos-x64_linux-arm": "7c5d9b932b4e80dc6d21ee934bd06da07148b17340f0e04b61c864e2fa0fb304",
        "macos-x64_linux-arm64": "e2008679a79e511054665b9bb8328a07abe46caf43303d54af48356f98e59ec8",
        "macos-x64_linux-riscv64": "5535277259c4b9f1318bb22b26627be2ea0f9670f6f5189c31465d39cbaa64d1",
        "macos-x64_linux-x64": "2a1dca02065477fb4a1e08133bdc9703e55582e8956b18f312edb0e79722cf4e",
        "windows-x64_linux-arm": "a5559347ca2e762e95ad990fb66ae96c163a67df9c74ea7b1b1fcca0517e993b",
        "windows-x64_linux-arm64": "3181ef61202354b85468e489b5e26be9b6f2f5b72cfcdc622d5130c08a63f00d",
        "windows-x64_linux-riscv64": "172b0f855f37c21c5c3591cc603795dd2db1dbf3824eeea8aff617e2f92b9149",
        "windows-x64_linux-x64": "ab1792f42076fe11cdbf6e396aa90c61c88269e66a19116fa1610c456188add6",
    },
    "3.14.3": {
        "linux-arm64_linux-arm": "6a07302014f3955e002e9c33d2e4f00b22c80006f3b9a8e1dab64467c0b38710",
        "linux-arm64_linux-riscv64": "cfea088314d96a6b569ffb9d66ace4b165a05cae424913fcc8a6e9201e03d42a",
        "linux-arm64_linux-x64": "dd8d75dec099d1538facac7662dcdb1e07e47cb380415fc2eea9f2a25d2fe4ea",
        "linux-x64_linux-arm": "39e0b6f6c2ba6f734c750bf597d49e49b63a9552f0ac345c2f8db82b2471dc80",
        "linux-x64_linux-arm64": "3834a3b033e58a7d7c7a9e6c5d3d58e86b5ee3e482e8497d00f100d3112e0d41",
        "linux-x64_linux-riscv64": "943d5799941da48f442db82846e4c6aa41a7a19fe3aeedfc066b554b9149d337",
        "macos-arm64_linux-arm": "589028aa1852666eae4762a2309fd6f6303a7e80d76b070c6e5d8b0ecfe139f3",
        "macos-arm64_linux-arm64": "5233ed044e982fa7a2cfac49557e5f6493bdc62f4a2127753616f2b2fd5102d9",
        "macos-arm64_linux-riscv64": "e437980e28bd6e914820bbeb8042df8ea8f4cb6fe305abc51474aa8639653f4d",
        "macos-arm64_linux-x64": "a8f01bd0ed65c71c85a94b1287c234601259d90d853ff8c69afad67d46d5031b",
        "macos-x64_linux-arm": "2fdef58cc819ea94983ac522f0cebe1097b023054ce152c2a49e1ef572788255",
        "macos-x64_linux-arm64": "e6b66f6b6c8c08c6665dd7e2259070b97d17c3aaf1b19b0d9545d2edb5889e72",
        "macos-x64_linux-riscv64": "84e0eac000f8abf7ca93e531bd1e6605bc589daad4b93f50c6237627994d60db",
        "macos-x64_linux-x64": "c8afb55fe191e8bf81e869055678b7e530d245ec740f82fd4a5c710584ed0321",
        "windows-x64_linux-arm": "eaeb5beaa4823270bceed81d452d715863c1e39076ee44758c4ff9cf3ee975bf",
        "windows-x64_linux-arm64": "a07ecd36699d450ba87fc6db966253cf1c5d4079c6ab58f71af559dfd18135f8",
        "windows-x64_linux-riscv64": "92017714b4947cee067529f1e671c1bdcd2c1d91812884672a3189ce60a23d26",
        "windows-x64_linux-x64": "7eb375246320bdcb1bac1fb8e7351c39174ca95e774c1cba9441bf5d1e3a5af7",
    },
    "3.14.2": {
        "linux-arm64_linux-arm": "15533e2099ab20a5f00953370947d163bf4748a93f8d8932996e5e465eacd0fc",
        "linux-arm64_linux-riscv64": "6415a7571fa5030e2398cdf8b1a31d96e4b16d5ee90889ac4cf97b346bfe7e09",
        "linux-arm64_linux-x64": "d72062c63966c34340b03a73942f26c6fd8a1d6b45886f3f1ae21abc035c6480",
        "linux-x64_linux-arm": "1db8aa3469f3ab06638e7c8c6f8b2b010d648d3b3826148065e0484a1b3c88fd",
        "linux-x64_linux-arm64": "043ec3c2070e2dd04a29c0f3e4e23e58f7666f81b540b6bd36f2f97e8450ada5",
        "linux-x64_linux-riscv64": "a29c6d7ca60943f0d7f9d63dbac07b8cafa902b286148459907722f0ff7dd8ae",
        "macos-arm64_linux-arm": "837c2f61ad8f9d8e03fc01e9aece80a6cd808b661cbc14c688fc2528b801bbd9",
        "macos-arm64_linux-arm64": "7d851406f995093285b0485747d646be939b110885402313a9a339702dda0b8c",
        "macos-arm64_linux-riscv64": "6a2df319359266896512623f2dc160a56c5ed76877608eae78077f846652171c",
        "macos-arm64_linux-x64": "2927655cc8f75f5eb7d9ac5a2f3f08fcdd12e7ca5bc2980a88fc73d3884f78f0",
        "macos-x64_linux-arm": "9326f25f9137dc1a3cf47bac1afd9da8551aa8c18bf2103aa5ad390c6f504198",
        "macos-x64_linux-arm64": "c573f5146bf672ca105be6f32af945c577e9580ce7b45992408c0d6663330911",
        "macos-x64_linux-riscv64": "69738d2833dfdc09a2cbdd74f13839a1d151052f498b7cbda2664eda86b13988",
        "macos-x64_linux-x64": "45a087dde0fc7f248bbfd145f2c471d5944e85e959ae17354f568df9cd792db8",
        "windows-x64_linux-arm": "69f37a3cb05fe0eb234a9dbcc85053408af1ec3543992fcadbd45c3bc40dcab6",
        "windows-x64_linux-arm64": "e2f2f06723e37d6053d991cccaaeacd03720a2ed38c738799c51149d4a8b1382",
        "windows-x64_linux-riscv64": "83bdc2f2d9b0e8fd8eb40969f0235eafa25b6b0728c8e60e6029019d5e2f8b9b",
        "windows-x64_linux-x64": "cd599bfd055e1afdfc5eef130b27c4dea924cfd8d61ad77c6cc6c8cfba68ff58",
    },
    "3.14.1": {
        "linux-arm64_linux-arm": "da372f7d4091b3363f13fdf20205ace55fba4fc10d99d92e0dead8f39da16de8",
        "linux-arm64_linux-riscv64": "226564dafc1151354171e8378d510b4b81abb6d55842a18d799cc50cc6ad320d",
        "linux-arm64_linux-x64": "6892d89852c30ba63f6b03580603817a590d7e982e52371ec7c2f931971228e5",
        "linux-x64_linux-arm": "337846ae8118ff4d05f8871f1fb582f472c0e7ba1f5e0cd59066ce8b01b01b34",
        "linux-x64_linux-arm64": "2916b009305a7a3a60acb9c6a36dc27071eeaa7a47797ebbaa69442f52715219",
        "linux-x64_linux-riscv64": "14005575483ca5811fbc4f5e21c6861771dff7365e993cf90916af2760c638b1",
        "macos-arm64_linux-arm": "867897ac14b16e6dc89aa65a9bfaf5e0ab85a61981bbfaca0103ed06f1de2f9f",
        "macos-arm64_linux-arm64": "1c7b4013028e385f1a2fe8b39750b341cf021868a452994b94e6886fb21d744f",
        "macos-arm64_linux-riscv64": "84025f8b977b4c5e144506d75798e937a0e053efb24eba0fce110b12bb1c1ecc",
        "macos-arm64_linux-x64": "37f3d6bd79ebf5829cdac95a80bac4210352752d37ea33593456e51167a9aca5",
        "macos-x64_linux-arm": "e6e006fec0215be75936ca65be36aacd8e537299efe7fd3c925e1a55ea9f6ddd",
        "macos-x64_linux-arm64": "75a16982b288c84c1694d1a7a32be5620c349ec4b5aba71625553a529e773af3",
        "macos-x64_linux-riscv64": "947fc674d573519a0f1c08ce495f7bf67253d409e64856904d189495966d857f",
        "macos-x64_linux-x64": "5535a45e1f724b7a10a6fe6ad0145aaea935316d561774c9cb3127c5339a6768",
        "windows-x64_linux-arm": "d826ddf93461def60c404bd16a36555336a8078986c1af5e7274bf24bfe86876",
        "windows-x64_linux-arm64": "6eeb4ea3c44249c99eeacff224507d900d1ba2b04a07ac0a81416fe863e09375",
        "windows-x64_linux-riscv64": "6a2bcba6156aadc4a559af9a8d2ef1532a985d0693208bb3cf97d5066aa69e6f",
        "windows-x64_linux-x64": "59f67aaa70808c9df2e1d223001f4342ea2441d342a0323f4c17c24d1f3245b1",
    },
    "3.14.0": {
        "linux-arm64_linux-arm": "f2cf6c4c4c8296a1fa80470542a6dc771b8a28e64bb1139f0a4bfc01f6d57153",
        "linux-arm64_linux-riscv64": "ac2742fbdf32ec2f39be71938f9f8a8d35bad7d488bef9b1e962d47ee7cb33a8",
        "linux-arm64_linux-x64": "3c54bc85d52f65e87b702ea00a2a80ca306049321a02b96991f442dd42599ffa",
        "linux-x64_linux-arm": "b186a32df97c25dc240d71d520f4ddb8d656eaaa2544a54a8de693e647b8e20a",
        "linux-x64_linux-arm64": "9200d51fc8abd2f6516293d594c9e87850e579966d9be9023f645be6c45e407c",
        "linux-x64_linux-riscv64": "e458747bbd22e6013ee638fc4f8e40eecf46239e670178f9be251ef88fad43d2",
        "macos-arm64_linux-arm": "66ae4c8d1b180e55a8dc4f62ee5f4a5ae1d0dc91676a110fb453d0c008ca23e9",
        "macos-arm64_linux-arm64": "46f697ea3580623d5e1efc595ff81132425d68d0ba4139c6b643c9c105ba7c41",
        "macos-arm64_linux-riscv64": "6113fc9ed55bc84bbd7edeacddeb6f882e108c3cefbc9bd039e26af35eac3ad3",
        "macos-arm64_linux-x64": "e0cea0d77ec8b72d5fd5995f5939945f06a77d749c34b7b8b349ada305b08801",
        "macos-x64_linux-arm": "18ee005e8a03d258e688627cc4f0dd74482cf2d3bd89ad7c3b14745137b86a43",
        "macos-x64_linux-arm64": "736bba06ccccb8294384ec7e2e820798a4c0b3abab9667dc7c9fd18f857b133e",
        "macos-x64_linux-riscv64": "da16f74edcc0449bfcd159e660d0d48edac0450a0c92ee9c0904e59b3ef88a11",
        "macos-x64_linux-x64": "7d29c51a2fb8534324f51120b8d988a4806353bd09de114f6ef050a3080d47be",
        "windows-x64_linux-arm": "20ba77922cddd1387ea208be07014032a6041ea5e0eb760d55132c978be55e69",
        "windows-x64_linux-arm64": "5235d7eb8be8124c2f4d7913ef46b83ff0c8e157757c2118afd6055b0f8fae85",
        "windows-x64_linux-riscv64": "886436bf1cf5cd92dce8ffe89ebf2c0f476c704c2be69771cb27d9efab8a322d",
        "windows-x64_linux-x64": "ea35080d6dea8a079ccdde30e86c3d6536747147e69fba778f52faf681e743f3",
    },
    "3.13.7": {
        "linux-arm64_linux-arm": "200bbb980cf261c6231e07ca8ac97a949e79102c62cb4f3a38c6967718824387",
        "linux-arm64_linux-riscv64": "bb4bbdffb92cf6f6192b498ea4c7406b579ba845bbef5086def29d2d7129ccc9",
        "linux-arm64_linux-x64": "bfe6cbb3847ea5726937f929fe70a6d06fc34f9d88fed4f8c6ff21ff551aae54",
        "linux-x64_linux-arm": "fdb09ad9623849887266a825ccea097f8c83ee231afec5e28c9c3f29c95f0ac1",
        "linux-x64_linux-arm64": "d19c9553d567728d291a93da65d7cb0689a009181ffc60c0e0705be037991dae",
        "linux-x64_linux-riscv64": "bb634b1190ef3225bb586f7044cbf24ee930018be09d5fa641dc858dabb27094",
        "macos-arm64_linux-arm": "f0114765fe36fd7ad102b5f512aa96f1985fcdcd95943c66d3e991c39f364f4b",
        "macos-arm64_linux-arm64": "4798cd931ef2ac2b36c4c58435453d8e031ebca4597b1741792f47411b50798f",
        "macos-arm64_linux-riscv64": "a267afcc583f682355ddee58935403e8c42b564637d09348fe053622bc551563",
        "macos-arm64_linux-x64": "02b65934edf048b1be092dbc5dd936203328113e5885889de3d49e4a6ab06f11",
        "macos-x64_linux-arm": "89574f48feb840b8f817269c8024c53b82d59d7d6cbeff10ed913a036542704c",
        "macos-x64_linux-arm64": "ffd03d896e350d98544de6320320b17adb8f18036d6194271df889f38da6d297",
        "macos-x64_linux-riscv64": "9d43ada694336db5236cc9b637dd2fa8d578b44248118c77bc2382b6be98a3ef",
        "macos-x64_linux-x64": "6d29717205e2968f236bd2d41528e84d5c2edac52838e6ea76d5a941aa7c5de5",
        "windows-x64_linux-arm": "31a089af2abd1298d7a447a31143b5393a1ac49bba7dc0c74afa76fd6e84637f",
        "windows-x64_linux-arm64": "3ee911e06e22efc46d70a7607f8aaf892d023a5664e652e418535ab5d1db2a59",
        "windows-x64_linux-riscv64": "1c77d9a526d5d4b8e6627b6b7b801531795f4d49578ad8a88e08dc091d3c0bc5",
        "windows-x64_linux-x64": "deb76f6c52eea23ce73875784f293b97e4cc85389730cf8e12cf72279f95886d",
    },
    "3.13.5": {
        "linux-arm64_linux-arm": "d514af001cd5fc5a05658a0e96648e637c9f65fd16c0aeaad070b161e6f89e58",
        "linux-arm64_linux-riscv64": "41da7a233b341c1c5087a2e62453f45a1558eae112bf5f31ec0b623a340c5cd4",
        "linux-arm64_linux-x64": "7ded57b21548ef17c050c9761a076f7214819b4d19f9f1538862e9b83875fda4",
        "linux-x64_linux-arm": "8a3c3f8ea44cf2cddd98af66adaaf6af95fca0ec269a649b18ee9a5b00921220",
        "linux-x64_linux-arm64": "ce3ad6675e530e1707242e8c1766a1918d32c454b83abe042f000187dd0c4c91",
        "linux-x64_linux-riscv64": "c40196c9c9767ce8714c3a8dd6a2423f888f5f097d6fb6aef2fb2d6f4a2d52ef",
        "macos-arm64_linux-arm": "4440e7e0e349f2d591364abb339df54011fd583bc5f895aae615bbcf276cda24",
        "macos-arm64_linux-arm64": "f5b730afa92b9fe6ef675ff244f64af951ba406bcf854b40d5fe0f308674a948",
        "macos-arm64_linux-riscv64": "d8f59b845c8b46901a35e75840739d39346d81630824f609d5d419e46f3b23a3",
        "macos-arm64_linux-x64": "00c9bbc2917d386defdfaad362933bcb43046851bcc7a492c03b590cdcb1afbd",
        "macos-x64_linux-arm": "ed39fc64789604ef7810b445c6ed4fa8c9faabbd82c2d81353bd0a21cef2b1ec",
        "macos-x64_linux-arm64": "976c0d4945435200ae8ff15244cad44699f87f195b6e027c09f193a55b2d6a57",
        "macos-x64_linux-riscv64": "44b140dc784992adb7d4c83a53ebf5fdd29ccb0edf290cedf633a6684994527a",
        "macos-x64_linux-x64": "fd036118af52635b4b4ad682fcc3829545a84d1983647a96cc6585b42499ca50",
        "windows-x64_linux-arm": "7c3c75a1bc52a88b71c5ab82b7158ae9ee68168d2d0f0666bd983e3446eb789e",
        "windows-x64_linux-arm64": "3dccaf204481766e2f31ae98137dfb8d4c4133c49a47e2bf6d8febc04c34d2b9",
        "windows-x64_linux-riscv64": "ba3dd42aeb8b0f1e3fe64f23116e45e091d739c25047c3a176e2148bc567de58",
        "windows-x64_linux-x64": "38be0d2905f7222811c25c1d3a44929b6e30383e097f4b839c6a8745463dd00c",
    },
    "3.12.2": {
        "linux-arm64_linux-arm": "510ce53c7dc6b0950a90fefc3d5f820e0f9649c7fa8f096ab78fb675fd3e573f",
        "linux-arm64_linux-riscv64": "8c08a6971e3fdba70b12329f89062cb69c9238cc9ae41cf155f739a35ad694ee",
        "linux-arm64_linux-x64": "1c284ac1a28018a8cfd460a7c483e1059f0e8d4b54f2cb79d3a182d4d423d2af",
        "linux-x64_linux-arm": "07b6023c99d7a7d8a9a7f8b0f37966c1a0a25d415f9f9c507b52062a7b713a0d",
        "linux-x64_linux-arm64": "803480376baae5cc5d6ae269cd1b4c87103e7a5976fc9336493ca89ac65668d2",
        "linux-x64_linux-riscv64": "aa539cb6cb7bc86274470d08447ea3f4014526be1ead60e057f38dcd0ebd879e",
        "macos-arm64_linux-arm": "c96967e16d6b131079dc63eef2731185de9864dc966978ff9472011035160eb1",
        "macos-arm64_linux-arm64": "08427d5a0d68a052a527b6a0172726f0aeb1d4b3dfc86e42df9f4f573db67dc9",
        "macos-arm64_linux-riscv64": "549692c82e0fffdfadb24181f43deef847adc7ac544acb34bc5c56f4469388d8",
        "macos-arm64_linux-x64": "823b4358cc870badaa415aee7f3334247491bf9d610cb69968e4f9927fbb7091",
        "macos-x64_linux-arm": "24ea6b59d99d2527ab44b45858c26fbdc27a2c61026be702b9c522ee63406412",
        "macos-x64_linux-arm64": "cc2a9f4cfc552ec7c1aa012ccfc9540eb158a8ad2426cc6c1df823878625b33e",
        "macos-x64_linux-riscv64": "3147ef200dc2309985b750a0854346ae0d4b88c5eafb94fb8935a7804340e16e",
        "macos-x64_linux-x64": "ebed2c1555a4c7d0520fa2da55608bc5421de04aac0ccf71a282af7a4e73e720",
        "windows-x64_linux-arm": "a6fdd980ed9c84ec8dc8277ed26923b70ce2d04ea4c6601c3a0cc6a1804d46e4",
        "windows-x64_linux-arm64": "ed4f82541b565e55bde1e3eab991df5da0b74a9f3d76ffb3e8c9351b22ce0ad9",
        "windows-x64_linux-riscv64": "f010bad4d360f284205d59371073bd224727c9950b8db336c4e806c948504028",
        "windows-x64_linux-x64": "d6a1fed00b3966488d3fbea1b97685cf8b92d4200565fcf6e8631db6f9fe9c13",
    },
}

# SHA256 checksums for cross-compilation target dartaotruntime binaries,
# keyed by SDK version and `<target_platform>`.
# Refresh with: bazel run //dart/private/tools:update_cross_sdk_versions
CROSS_DARTAOTRUNTIME_VERSIONS = {
    "3.14.5": {
        "linux-arm": "ee66777c3424a8f39210f7512f2fac819fdc9f701014e26d6539f6507bcdd349",
        "linux-arm64": "968969ae700e612d63e21df41525b92296ec3c29eaae91f36de8eed331f7e8d6",
        "linux-riscv64": "cb11ecb08f0bd73527e1668ea201f6963ace05ba8520d5d3cbb15c42dc64f038",
        "linux-x64": "b2d3e54a23251686ced6817315cfcf86ed6143e46c847a336dfae63f98ac0656",
    },
    "3.14.4": {
        "linux-arm": "8b3921048d93c39ebb332701a92823a31d21329f66e35e40f52ae2897acb2a8e",
        "linux-arm64": "a2010b532107bfce77d3ae2ad7fc83169d4bbe69800236a853620efc2587af34",
        "linux-riscv64": "dbfdcf22dfc7d3b12c63839b48a8e2a1f2972f5f98fe43e4744ab4223b107855",
        "linux-x64": "ebf9d3a1f79b5f88c5f89b34e8d9318d1b2919ac6a5caf985434f267a8286ebf",
    },
    "3.14.3": {
        "linux-arm": "7c43d868b0f4ac4518ff7b10a7068006f001268a381f9d72a2946e9dafec40f5",
        "linux-arm64": "d99e28879ea78b878b50a7f0ca067c313760ad1d87556b5e169b3e8614cbe5a7",
        "linux-riscv64": "afca5a5159689d542bbc53eed5ecd74679220176a87d7c2d656621f7698f02bd",
        "linux-x64": "993b93e17ab75755e9d750dd317382537bec3e990bc68221132ad9178ee2bd35",
    },
    "3.14.2": {
        "linux-arm": "4278344fde95442c8206ac0cd0efc5d3339a03e9058cc9494155c0a9b246dbee",
        "linux-arm64": "a46995c1e60064d3355d4b2effd1f28d9ff1b6e313024ba4d7767ddb82c1b89e",
        "linux-riscv64": "5a1b8dfc69eeb4e2964695da242011aefbe9b64944d5f19504ce351b0d84421d",
        "linux-x64": "68a359ffe836b4463179a2b3eea3adbfa382bebeb1a614d2a984ac8a182aeb99",
    },
    "3.14.1": {
        "linux-arm": "23bf32f07994a6edfa6f7862cd2181e657d67385e2cfcb5b0a9936e11269d0c9",
        "linux-arm64": "8e5309510570275424eafccf3e5686626eeee475649a7c31844e1b391e9d4579",
        "linux-riscv64": "11d7913fd402d1306fbac7a4fac1481d7dd6d4ee33c9be14bb477b3f0a27cb6b",
        "linux-x64": "39597552b13d642c5b8661dd16b2f2cef4ca54492d125a69df9ef20a9a7bc2db",
    },
    "3.14.0": {
        "linux-arm": "bf41783424c8bc5755b98a74425d51446d6cc19eaafac40a945351d1a0ca780a",
        "linux-arm64": "4c0e6f09c2ea7601d5d410bf1192ddace65d95fd40613ba980a265d4e5bc6f92",
        "linux-riscv64": "50991a1d6fbe2db4eba0a1893b6a307156bbdebcaef2bbd727e6f324abdd6e68",
        "linux-x64": "c97004ecd074ebabc2eb09e69cb9f35f7345eb5a168ca2bec21815668da4f82a",
    },
    "3.13.7": {
        "linux-arm": "45015883bc8e54e7d85efe29abdffed9885507cadb88b5d277dbb574c0725297",
        "linux-arm64": "b589bcfa4005be37ed1e34bf8189f7fcf2ef486583e275ea777cfa823b0ea133",
        "linux-riscv64": "813fd0d454974bafebd61019786ac67af902c2ed0b53b168fa096b1e76714ed5",
        "linux-x64": "3599c987228070f342c80d29353f496c8efc72c620c75fc4d59e5671666b2f72",
    },
    "3.13.5": {
        "linux-arm": "952db10b55516ee28d5c28702b0bd0a0ec7bc19dd0a32358d35bd6a0467273b5",
        "linux-arm64": "f88a85bd246f958f2591fc2c0bdec770d06a0f8eecd9b233f1641b87e5320210",
        "linux-riscv64": "fe571b94cb649f0dcdfe23e9567873b3a6bd7013bf66733b11d871fc0602fe5d",
        "linux-x64": "a123bbc2f6687329b7257fab7f986f20e518b13d2b87761beb2b736c2ef8da7b",
    },
    "3.12.2": {
        "linux-arm": "1a2cfb3b35ee3b310325558394060c8b354734b6af748276ded774b435dea939",
        "linux-arm64": "1151399ef2277c866016f0cb9369022c899875480ee9a774af2a01a216f6c9bd",
        "linux-riscv64": "d884dc09413557b25a9279439cd70d22a086c7ecf8ad21590f7d98c11da10491",
        "linux-x64": "297f6b68adf22140d0bfc92cf974dc0e22bd54be6e15d730b911ad5b661d6a89",
    },
}
