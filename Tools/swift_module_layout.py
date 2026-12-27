"""Swift module identities used by independent build-layout fixture checks.

The shipped App imports only TrainerCore, while each installed game has
its own separately compiled Worker. These names are shared with the
retained synthetic selection and binding oracles.
"""
SWIFT_PACKAGE_NAME = 'MacGamingTrainer'
SWIFT_CORE_MODULE = 'TrainerCore'
SWIFT_APP_MODULE = 'TrainerApp'
