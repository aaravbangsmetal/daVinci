const c = @import("engine_c");

pub const Error = error{
    OutOfMemory,
    InvalidValue,
    OutOfSpace,
    NoValue,
    InputOutput,
    LimitExceeded,
    Rejected,
    Unsupported,
    UnexpectedEngineResult,
    ProcessingFailed,
    TerminalFailed,
    ReentrantCall,
};

pub fn check(result: c.GhosttyResult) Error!void {
    return switch (result) {
        c.GHOSTTY_SUCCESS => {},
        c.GHOSTTY_OUT_OF_MEMORY => error.OutOfMemory,
        c.GHOSTTY_INVALID_VALUE => error.InvalidValue,
        c.GHOSTTY_OUT_OF_SPACE => error.OutOfSpace,
        c.GHOSTTY_NO_VALUE => error.NoValue,
        c.GHOSTTY_IO_ERROR => error.InputOutput,
        c.GHOSTTY_LIMIT_EXCEEDED => error.LimitExceeded,
        c.GHOSTTY_REJECTED => error.Rejected,
        c.GHOSTTY_UNSUPPORTED => error.Unsupported,
        else => error.UnexpectedEngineResult,
    };
}
