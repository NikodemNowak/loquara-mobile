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
