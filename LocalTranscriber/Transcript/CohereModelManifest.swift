import Foundation

// The pinned Core ML conversions of Cohere Transcribe 2 (doc-3 Addendum 18), with the
// sizes and SHA-256 that AnySpeechRecognizer 0.4.1 pins for them
// (CohereModelManifest+BuiltIn.swift). Take both from the package again when it is upgraded.
nonisolated extension ModelManifest {
    static let cohereNano = ModelManifest(
        title: "Cohere Transcribe 2 Nano",
        name: "cohere-transcribe-2.0-nano",
        source: URL(string: "https://huggingface.co/mattt/cohere-transcribe-2.0-nano-coreml/resolve/96c4d63d020f86ff192f938621da6b7c321abc2c")!,
        preparedKey: "cohereNanoPreparedOnOSBuild",
        files: [
            File(path: "AudioEncoder.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "052cea136d36f94c5dbe4766e8bf16ed803288216910d3246fc0b222c0feed5b"),
            File(path: "AudioEncoder.mlmodelc/coremldata.bin", size: 1112, sha256: "b52e8db7f54d523d7aaeddfae59fa318c4bfb53c85182c38657b562d6b35d92e"),
            File(path: "AudioEncoder.mlmodelc/metadata.json", size: 4191, sha256: "ada69d983d0657a1f6a653560f26e520b659120d3ccfea670cd181c7866a9caf"),
            File(path: "AudioEncoder.mlmodelc/model.mil", size: 1018116, sha256: "3b07cc46176464a6233793f85f910872cd0f8d66dbece86934fd74d4e05eb17b"),
            File(path: "AudioEncoder.mlmodelc/weights/weight.bin", size: 734146752, sha256: "ad0d2470a2f78a04e31b0c99a7321f1c207b8442877b48b8a55974173ae15269"),
            File(path: "LICENSE", size: 10173, sha256: "a6cba85bc92e0cff7a450b1d873c0eaa2e9fc96bf472df0247a26bec77bf3ff9"),
            File(path: "NOTICE", size: 1335, sha256: "b2b6c748596a5709cadcf25d1f90091a49c5386fe5ea7da736c98a867dc9f084"),
            File(path: "TextDecoder.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "7308822fd7fbb6f8d3e02bca1167c164045a023817d7d8acba7c5db6d97d364a"),
            File(path: "TextDecoder.mlmodelc/coremldata.bin", size: 1588, sha256: "0e80a007b1502239081ecf6464cff79a880bbe7d3ff6240e83c709e623e70a2c"),
            File(path: "TextDecoder.mlmodelc/metadata.json", size: 8326, sha256: "855177edba84b3d04b943c1ab7f40d7b2dfc0f1faa03517498473d6cf4a5edca"),
            File(path: "TextDecoder.mlmodelc/model.mil", size: 182763, sha256: "6881f4614eab3e693369cade95af241e1d30b09d0538313c0437f6bf062b0079"),
            File(path: "TextDecoder.mlmodelc/weights/weight.bin", size: 151335296, sha256: "de3ca9ba96cf3d6c2a3f239ef8f9e521b8a82cfcf29d4a4e2df6c859930fe66d"),
            File(path: "WordAligner.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "2592cf8cde3ef0d70e81b705f4bdc787c229828ca23951a9fac3a696b1f88dce"),
            File(path: "WordAligner.mlmodelc/coremldata.bin", size: 1110, sha256: "a08304ed6c335ef11cf7a72c2b0c4d3266a756f0c30c8db5924f5bd4d61977e2"),
            File(path: "WordAligner.mlmodelc/metadata.json", size: 3923, sha256: "431f60457c87e81dddc0605d891225f3ad6ee90f76f586ce22476debc9387743"),
            File(path: "WordAligner.mlmodelc/model.mil", size: 32097, sha256: "6423e5e716e9ab45147629a01a2e87caff087a0ff9d580d74babf4a4d3580fe3"),
            File(path: "WordAligner.mlmodelc/weights/weight.bin", size: 53810496, sha256: "b6f8e36177bfecf6daf4638ac50a4f8383b98f5f7f5c3e83073aa61ae83cbc18"),
            File(path: "cohere_transcribe_config.json", size: 886, sha256: "03d87da16bffe19b6fff2558ae173313a1b6532290ce4d19ae8013c311034c17"),
            File(path: "tokenizers.json", size: 1272358, sha256: "0c0bcbba00086c24a64ca1aeec97770697d4b9621893f5b104d6e424c73b943e"),
        ]
    )

    static let cohere = ModelManifest(
        title: "Cohere Transcribe 2",
        name: "cohere-transcribe-2.0",
        source: URL(string: "https://huggingface.co/mattt/cohere-transcribe-2.0-coreml/resolve/4e421e8854e2f54fbf2d41c32853a124994ae48f")!,
        preparedKey: "coherePreparedOnOSBuild",
        files: [
            File(path: "AudioEncoder.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "19c25d3297d02b9fbe5c59491af0ffba8572d4821300282a5ad5fe67a724eab6"),
            File(path: "AudioEncoder.mlmodelc/coremldata.bin", size: 1139, sha256: "0245c507541f82d72bf025ec104f8461d94b73edc608b6781ec62ecb0e52c838"),
            File(path: "AudioEncoder.mlmodelc/metadata.json", size: 4282, sha256: "5b564dd4dd42d975b4c64732fae508e0d568b1cf305c7446d2408833c707fe39"),
            File(path: "AudioEncoder.mlmodelc/model.mil", size: 2154576, sha256: "84cf52f480404cd3cf8e1697cb1bc6e4c821336b50735abafb29c92bd080a09d"),
            File(path: "AudioEncoder.mlmodelc/weights/weight.bin", size: 1996018304, sha256: "be6e8ec03ce085c3ce32f6cd9b00ba01ac1eb9f3b0caecfb93dbe9d63a35f114"),
            File(path: "LICENSE", size: 10173, sha256: "a6cba85bc92e0cff7a450b1d873c0eaa2e9fc96bf472df0247a26bec77bf3ff9"),
            File(path: "NOTICE", size: 1522, sha256: "a7b6f5513554fd65eb579e85ec4fd0fa506e4e140e33ae0ec249c7ff4c79dbce"),
            File(path: "TextDecoder.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "680304edbe6b25a6e96660ae83c8619fecca76055ec52a528d55e7319b3fa8d5"),
            File(path: "TextDecoder.mlmodelc/coremldata.bin", size: 2159, sha256: "e28da118c72106fcce492036d783558ae620d11d8317e2f6b0806d0010e345c1"),
            File(path: "TextDecoder.mlmodelc/metadata.json", size: 12766, sha256: "d6303d6915a2fc3f9ebf1e95cbc5b605afc5ec8ab9a0fb59ee2bd7ab2cd0e99e"),
            File(path: "TextDecoder.mlmodelc/model.mil", size: 369297, sha256: "07c6fbc0ba049acf74adb1af1f5940c74037054f845538964ce4529159704873"),
            File(path: "TextDecoder.mlmodelc/weights/weight.bin", size: 151568000, sha256: "be2ca36bf95443db04c3ee338a4a94e53757d4652711216a6eec35d20cefd936"),
            File(path: "WordAligner.mlmodelc/analytics/coremldata.bin", size: 243, sha256: "85580446077288e8546a5250344581a6394654dc36d40624c63bb2e461340d65"),
            File(path: "WordAligner.mlmodelc/coremldata.bin", size: 1137, sha256: "3b7c80015ebb79abe4a1f602eed343b8249a2f13b6d336cddae0d69de90cb196"),
            File(path: "WordAligner.mlmodelc/metadata.json", size: 3954, sha256: "399b8c80bef83d596fe45c1bdb3a85449b5df5d8ff778edce5760cf179640d8f"),
            File(path: "WordAligner.mlmodelc/model.mil", size: 32105, sha256: "3158dd7a00085dc8edbe38660520667b1d9ee8f6e9705764798adb5152384f6d"),
            File(path: "WordAligner.mlmodelc/weights/weight.bin", size: 84983104, sha256: "6a323cbdc88b8a95864c2641acd4689694dd0acb426f772c6ee285cb6f50c3ef"),
            File(path: "cohere_transcribe_config.json", size: 887, sha256: "3e36be25934e76b4ca26ceb906d1f013ef1a985038747dcdc99071e6e7b35cbf"),
            File(path: "tokenizers.json", size: 1272358, sha256: "0c0bcbba00086c24a64ca1aeec97770697d4b9621893f5b104d6e424c73b943e"),
        ]
    )
}
