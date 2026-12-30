s=open('project.yml').read()
s=s.rstrip()+'''

  QATests:
    type: bundle.ui-testing
    platform: iOS
    sources: [QATests]
    dependencies:
      - target: Loquara
    settings:
      base:
        PRODUCT_BUNDLE_IDENTIFIER: io.loquara.qatests
        GENERATE_INFOPLIST_FILE: YES

schemes:
  Loquara:
    build:
      targets:
        Loquara: all
        QATests: [test]
    test:
      targets: [QATests]
'''
open('project.yml','w').write(s.replace('CODE_SIGNING_ALLOWED: NO','CODE_SIGNING_ALLOWED: YES'))

# Runs the real intent as early as possible in a cold launch, while the app is still inactive.
p='Loquara/LoquaraApp.swift'
s=open(p,encoding='utf-8').read()
s=s.replace("    var body: some Scene {","""    init() {
        if CommandLine.arguments.contains("-qaIntent") {
            Task { @MainActor in
                print("QA state", UIApplication.shared.applicationState.rawValue)
                _ = try? await ToggleDictationIntent().perform()
            }
        }
    }

    var body: some Scene {""",1)
open(p,'w',encoding='utf-8').write(s)
