-- tests/unit/platform/fs_contract.lua - fs contract shared by mock and cc backends.
-- SPDX-License-Identifier: GPL-3.0-or-later
--
-- Usage: local tests = require("tests.unit.platform.fs_contract")(setup)
-- `setup()` returns (fs_backend, scratch_dir) with a clean, writable scratch_dir.
-- Contract: docs/decisions/0002-platform-shim-interface.md.

return function(setup)
    local T = {}

    local function write(fsb, path, data, mode)
        local h = assert(fsb.open(path, mode or "w"))
        assert(h.write(data))
        h.close()
    end

    local function fails(res, err, want, label)
        assert(res == nil, label .. ": expected failure")
        assert(err == want, label .. ": expected " .. want .. " got " .. tostring(err))
    end

    function T.write_read_roundtrip()
        local fsb, d = setup()
        write(fsb, d .. "/a.bin", "hello")
        local h = assert(fsb.open(d .. "/a.bin", "r"))
        assert(h.read(2) == "he")
        assert(h.read(100) == "llo")
        assert(h.read(1) == nil, "EOF must return nil")
        assert(h.read_all() == "", "read_all at EOF must be empty string")
        h.close()
        assert(fsb.size(d .. "/a.bin") == 5)
    end

    function T.append_and_truncate()
        local fsb, d = setup()
        write(fsb, d .. "/a", "abc")
        write(fsb, d .. "/a", "def", "a")
        local h = assert(fsb.open(d .. "/a", "r"))
        assert(h.read_all() == "abcdef")
        h.close()
        write(fsb, d .. "/a", "z", "w")
        h = assert(fsb.open(d .. "/a", "r"))
        assert(h.read_all() == "z")
        h.close()
    end

    function T.seek()
        local fsb, d = setup()
        write(fsb, d .. "/s", "hello")
        local h = assert(fsb.open(d .. "/s", "r"))
        assert(h.seek("set", 1) == 1)
        assert(h.read(2) == "el")
        assert(h.seek("end", 0) == 5)
        assert(h.seek("cur", 0) == 5)
        h.close()
    end

    function T.open_errors()
        local fsb, d = setup()
        local r, e = fsb.open(d .. "/missing", "r")
        fails(r, e, "ENOENT", "open missing")
        assert(fsb.make_dir(d .. "/dir"))
        r, e = fsb.open(d .. "/dir", "r")
        fails(r, e, "EISDIR", "open dir r")
        r, e = fsb.open(d .. "/dir", "w")
        fails(r, e, "EISDIR", "open dir w")
        write(fsb, d .. "/file", "x")
        r, e = fsb.open(d .. "/file/child", "w")
        fails(r, e, "ENOTDIR", "open under file")
        r, e = fsb.open(d .. "/file", "x")
        fails(r, e, "EINVAL", "bad mode")
    end

    function T.write_creates_parents()
        local fsb, d = setup()
        write(fsb, d .. "/p/q/r.txt", "x")
        assert(fsb.is_dir(d .. "/p/q"))
        assert(fsb.exists(d .. "/p/q/r.txt"))
    end

    function T.handle_misuse_is_ebadf()
        local fsb, d = setup()
        write(fsb, d .. "/f", "abc")
        local h = assert(fsb.open(d .. "/f", "r"))
        local r, e = h.write("x")
        fails(r, e, "EBADF", "write on r")
        h.close()
        r, e = h.read(1)
        fails(r, e, "EBADF", "read after close")
        local w = assert(fsb.open(d .. "/g", "w"))
        r, e = w.read(1)
        fails(r, e, "EBADF", "read on w")
        w.close()
    end

    function T.list()
        local fsb, d = setup()
        write(fsb, d .. "/b", "1")
        write(fsb, d .. "/a", "2")
        assert(fsb.make_dir(d .. "/c"))
        local names = assert(fsb.list(d))
        assert(table.concat(names, ",") == "a,b,c", table.concat(names, ","))
        local r, e = fsb.list(d .. "/a")
        fails(r, e, "ENOTDIR", "list file")
        r, e = fsb.list(d .. "/none")
        fails(r, e, "ENOENT", "list missing")
    end

    function T.make_dir()
        local fsb, d = setup()
        assert(fsb.make_dir(d .. "/x/y/z"))
        assert(fsb.is_dir(d .. "/x/y/z"))
        assert(fsb.make_dir(d .. "/x/y/z"), "idempotent")
        write(fsb, d .. "/f", "1")
        local r, e = fsb.make_dir(d .. "/f")
        fails(r, e, "EEXIST", "make_dir over file")
        r, e = fsb.make_dir(d .. "/f/sub")
        fails(r, e, "ENOTDIR", "make_dir under file")
    end

    function T.delete()
        local fsb, d = setup()
        write(fsb, d .. "/t/a/b.txt", "1")
        assert(fsb.delete(d .. "/t"))
        assert(not fsb.exists(d .. "/t"))
        assert(fsb.delete(d .. "/t"), "deleting a missing path succeeds")
    end

    function T.size()
        local fsb, d = setup()
        write(fsb, d .. "/f", "1234")
        assert(fsb.size(d .. "/f") == 4)
        assert(fsb.make_dir(d .. "/dd"))
        assert(fsb.size(d .. "/dd") == 0)
        local r, e = fsb.size(d .. "/none")
        fails(r, e, "ENOENT", "size missing")
    end

    function T.move_and_copy()
        local fsb, d = setup()
        write(fsb, d .. "/src/f.txt", "data")
        assert(fsb.copy(d .. "/src", d .. "/cp"))
        assert(fsb.exists(d .. "/src/f.txt") and fsb.exists(d .. "/cp/f.txt"))
        assert(fsb.move(d .. "/src", d .. "/mv"))
        assert(not fsb.exists(d .. "/src") and fsb.exists(d .. "/mv/f.txt"))
        local r, e = fsb.move(d .. "/mv", d .. "/cp")
        fails(r, e, "EEXIST", "move onto existing")
        r, e = fsb.copy(d .. "/mv", d .. "/cp")
        fails(r, e, "EEXIST", "copy onto existing")
        r, e = fsb.move(d .. "/none", d .. "/n2")
        fails(r, e, "ENOENT", "move missing")
        r, e = fsb.copy(d .. "/mv", d .. "/mv/inside")
        fails(r, e, "EINVAL", "copy into itself")
        r, e = fsb.copy(d .. "/mv", d .. "/nodir/x")
        fails(r, e, "ENOENT", "copy to missing parent")
    end

    function T.capacity_reporting()
        local fsb = setup()
        assert(type(fsb.free_space()) == "number")
        assert(type(fsb.capacity()) == "number")
    end

    return T
end
