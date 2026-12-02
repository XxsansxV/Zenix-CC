-- kernel/core/errno.lua - POSIX.1-2024 symbolic error numbers.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Kernel functions return `nil, errno.<NAME>` on failure (ARCHITECTURE.md §3.3).
-- Platform shim backends return symbolic names ("ENOENT", ...), converted via
-- `errno.from_name()` (docs/decisions/0002-platform-shim-interface.md).
-- Spec: POSIX.1-2024, Base Definitions, <errno.h>.

local M = {}

M.EPERM           = 1
M.ENOENT          = 2
M.ESRCH           = 3
M.EINTR           = 4
M.EIO             = 5
M.ENXIO           = 6
M.E2BIG           = 7
M.ENOEXEC         = 8
M.EBADF           = 9
M.ECHILD          = 10
M.EAGAIN          = 11
M.ENOMEM          = 12
M.EACCES          = 13
M.EFAULT          = 14
M.EBUSY           = 16
M.EEXIST          = 17
M.EXDEV           = 18
M.ENODEV          = 19
M.ENOTDIR         = 20
M.EISDIR          = 21
M.EINVAL          = 22
M.ENFILE          = 23
M.EMFILE          = 24
M.ENOTTY          = 25
M.ETXTBSY         = 26
M.EFBIG           = 27
M.ENOSPC          = 28
M.ESPIPE          = 29
M.EROFS           = 30
M.EMLINK          = 31
M.EPIPE           = 32
M.EDOM            = 33
M.ERANGE          = 34
M.EDEADLK         = 35
M.ENAMETOOLONG    = 36
M.ENOLCK          = 37
M.ENOSYS          = 38
M.ENOTEMPTY       = 39
M.ELOOP           = 40
M.ENOMSG          = 42
M.EIDRM           = 43
M.ENOLINK         = 67
M.EPROTO          = 71
M.EMULTIHOP       = 72
M.EBADMSG         = 74
M.EOVERFLOW       = 75
M.EILSEQ          = 84
M.ENOTSOCK        = 88
M.EDESTADDRREQ    = 89
M.EMSGSIZE        = 90
M.EPROTOTYPE      = 91
M.ENOPROTOOPT     = 92
M.EPROTONOSUPPORT = 93
M.EOPNOTSUPP      = 95
M.EAFNOSUPPORT    = 97
M.EADDRINUSE      = 98
M.EADDRNOTAVAIL   = 99
M.ENETDOWN        = 100
M.ENETUNREACH     = 101
M.ENETRESET       = 102
M.ECONNABORTED    = 103
M.ECONNRESET      = 104
M.ENOBUFS         = 105
M.EISCONN         = 106
M.ENOTCONN        = 107
M.ETIMEDOUT       = 110
M.ECONNREFUSED    = 111
M.EHOSTUNREACH    = 113
M.EALREADY        = 114
M.EINPROGRESS     = 115
M.ESTALE          = 116
M.EDQUOT          = 122
M.ECANCELED       = 125
M.EOWNERDEAD      = 130
M.ENOTRECOVERABLE = 131

-- POSIX.1-2024 allows EWOULDBLOCK == EAGAIN and ENOTSUP == EOPNOTSUPP.
M.EWOULDBLOCK     = M.EAGAIN
M.ENOTSUP         = M.EOPNOTSUPP

local MESSAGES = {
    [M.EPERM]           = "Operation not permitted",
    [M.ENOENT]          = "No such file or directory",
    [M.ESRCH]           = "No such process",
    [M.EINTR]           = "Interrupted function call",
    [M.EIO]             = "Input/output error",
    [M.ENXIO]           = "No such device or address",
    [M.E2BIG]           = "Argument list too long",
    [M.ENOEXEC]         = "Executable file format error",
    [M.EBADF]           = "Bad file descriptor",
    [M.ECHILD]          = "No child processes",
    [M.EAGAIN]          = "Resource temporarily unavailable",
    [M.ENOMEM]          = "Not enough space",
    [M.EACCES]          = "Permission denied",
    [M.EFAULT]          = "Bad address",
    [M.EBUSY]           = "Device or resource busy",
    [M.EEXIST]          = "File exists",
    [M.EXDEV]           = "Improper link",
    [M.ENODEV]          = "No such device",
    [M.ENOTDIR]         = "Not a directory",
    [M.EISDIR]          = "Is a directory",
    [M.EINVAL]          = "Invalid argument",
    [M.ENFILE]          = "Too many open files in system",
    [M.EMFILE]          = "Too many open files",
    [M.ENOTTY]          = "Inappropriate I/O control operation",
    [M.ETXTBSY]         = "Text file busy",
    [M.EFBIG]           = "File too large",
    [M.ENOSPC]          = "No space left on device",
    [M.ESPIPE]          = "Invalid seek",
    [M.EROFS]           = "Read-only file system",
    [M.EMLINK]          = "Too many links",
    [M.EPIPE]           = "Broken pipe",
    [M.EDOM]            = "Mathematics argument out of domain",
    [M.ERANGE]          = "Result too large",
    [M.EDEADLK]         = "Resource deadlock would occur",
    [M.ENAMETOOLONG]    = "Filename too long",
    [M.ENOLCK]          = "No locks available",
    [M.ENOSYS]          = "Functionality not supported",
    [M.ENOTEMPTY]       = "Directory not empty",
    [M.ELOOP]           = "Too many levels of symbolic links",
    [M.ENOMSG]          = "No message of the desired type",
    [M.EIDRM]           = "Identifier removed",
    [M.ENOLINK]         = "Link has been severed",
    [M.EPROTO]          = "Protocol error",
    [M.EMULTIHOP]       = "Multihop attempted",
    [M.EBADMSG]         = "Bad message",
    [M.EOVERFLOW]       = "Value too large to be stored in data type",
    [M.EILSEQ]          = "Illegal byte sequence",
    [M.ENOTSOCK]        = "Not a socket",
    [M.EDESTADDRREQ]    = "Destination address required",
    [M.EMSGSIZE]        = "Message too large",
    [M.EPROTOTYPE]      = "Protocol wrong type for socket",
    [M.ENOPROTOOPT]     = "Protocol not available",
    [M.EPROTONOSUPPORT] = "Protocol not supported",
    [M.EOPNOTSUPP]      = "Operation not supported on socket",
    [M.EAFNOSUPPORT]    = "Address family not supported",
    [M.EADDRINUSE]      = "Address in use",
    [M.EADDRNOTAVAIL]   = "Address not available",
    [M.ENETDOWN]        = "Network is down",
    [M.ENETUNREACH]     = "Network unreachable",
    [M.ENETRESET]       = "Connection aborted by network",
    [M.ECONNABORTED]    = "Connection aborted",
    [M.ECONNRESET]      = "Connection reset",
    [M.ENOBUFS]         = "No buffer space available",
    [M.EISCONN]         = "Socket is connected",
    [M.ENOTCONN]        = "The socket is not connected",
    [M.ETIMEDOUT]       = "Connection timed out",
    [M.ECONNREFUSED]    = "Connection refused",
    [M.EHOSTUNREACH]    = "Host is unreachable",
    [M.EALREADY]        = "Connection already in progress",
    [M.EINPROGRESS]     = "Operation in progress",
    [M.ESTALE]          = "Stale file handle",
    [M.EDQUOT]          = "Quota exceeded",
    [M.ECANCELED]       = "Operation canceled",
    [M.EOWNERDEAD]      = "Previous owner died",
    [M.ENOTRECOVERABLE] = "State not recoverable",
}

-- Reverse lookup table: code -> canonical symbolic name (aliases excluded).
local NAMES = {}
for k, v in pairs(M) do
    if type(v) == "number" and k ~= "EWOULDBLOCK" and k ~= "ENOTSUP" then
        NAMES[v] = k
    end
end

--- Convert a symbolic errno name (e.g. "ENOENT") to its integer code.
-- @param sym string Symbolic name.
-- @return number|nil code Integer errno, or nil if unknown.
function M.from_name(sym)
    if type(sym) ~= "string" then
        return nil
    end
    local v = M[sym]
    if type(v) == "number" then
        return v
    end
    return nil
end

--- Return the canonical symbolic name for an integer errno code.
-- @param code number Integer errno.
-- @return string|nil sym Symbolic name (e.g. "ENOENT"), or nil if unknown.
function M.name(code)
    return NAMES[code]
end

--- Return a human-readable message for an errno code (POSIX strerror()).
-- @param code number Integer errno.
-- @return string msg Description, or "Unknown error".
-- Spec: POSIX.1-2024, strerror().
function M.strerror(code)
    return MESSAGES[code] or "Unknown error"
end

--- Test whether `code` is a known errno integer.
-- @param code any
-- @return boolean
function M.is_valid(code)
    return NAMES[code] ~= nil
end

--- Initialize module (no-op). @return boolean ok
function M.init()
    return true
end

--- Self-test: verify canonical codes, aliases, and name round-trip.
-- @return boolean ok
-- @return string|nil msg
function M.selftest()
    if M.from_name("ENOENT") ~= M.ENOENT or M.name(M.ENOENT) ~= "ENOENT" then
        return false, "ENOENT round-trip failed"
    end
    if M.EWOULDBLOCK ~= M.EAGAIN or M.from_name("EWOULDBLOCK") ~= M.EAGAIN then
        return false, "EWOULDBLOCK alias mismatch"
    end
    if M.strerror(M.EINVAL) ~= "Invalid argument" then
        return false, "strerror(EINVAL) mismatch"
    end
    if M.from_name("NOT_AN_ERRNO") ~= nil or M.is_valid(99999) then
        return false, "invalid errno accepted"
    end
    return true
end

return M
