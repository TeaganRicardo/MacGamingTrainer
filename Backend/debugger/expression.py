"""LLDB options for one C expression on the stopped thread that holds the game."""


def expression_options(lldb, timeout_microseconds):
    """No other thread runs, breakpoints are ignored and a failure unwinds the frame."""
    options = lldb.SBExpressionOptions()
    options.SetLanguage(lldb.eLanguageTypeC_plus_plus)
    options.SetTimeoutInMicroSeconds(timeout_microseconds)
    options.SetIgnoreBreakpoints(True)
    options.SetUnwindOnError(True)
    options.SetStopOthers(True)
    options.SetTryAllThreads(False)
    return options
