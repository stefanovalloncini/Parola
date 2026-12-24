#if os(macOS)
import Darwin

/// Finds out whether a file is in use, by looking at what every process has open.
enum OpenFiles {
    private struct FileID: Hashable {
        let device: UInt32
        let inode: UInt64
    }

    /// Whether any process this user may look into has one of the files open, apart from those that only watch it for changes. A file that can't be read counts as open.
    static func isAnyOpen(of paths: [String]) -> Bool {
        var wanted: Set<FileID> = []
        for path in paths {
            var info = stat()
            guard stat(path, &info) == 0 else { return true }
            wanted.insert(FileID(device: UInt32(bitPattern: info.st_dev), inode: UInt64(info.st_ino)))
        }
        guard !wanted.isEmpty else { return false }
        let pids = list(of: pid_t.self) { proc_listpids(UInt32(PROC_ALL_PIDS), 0, $0, $1) }
        return pids.isEmpty || pids.contains { $0 > 0 && process($0, hasOpen: wanted) }
    }

    // proc_listpidspath skips a whole process when one of its descriptors closes while it looks: https://github.com/apple-oss-distributions/xnu/blob/main/libsyscall/wrappers/libproc/proc_listpidspath.c
    private static func process(_ pid: pid_t, hasOpen wanted: Set<FileID>) -> Bool {
        let descriptors = list(of: proc_fdinfo.self) { proc_pidinfo(pid, PROC_PIDLISTFDS, 0, $0, $1) }
        return descriptors.contains { descriptor in
            guard descriptor.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) else { return false }
            var file = vnode_fdinfo()
            let size = Int32(MemoryLayout<vnode_fdinfo>.size)
            guard proc_pidfdinfo(pid, descriptor.proc_fd, PROC_PIDFDVNODEINFO, &file, size) == size,
                  file.pfi.fi_openflags & UInt32(O_EVTONLY) == 0 else { return false }
            return wanted.contains(FileID(device: file.pvi.vi_stat.vst_dev, inode: file.pvi.vi_stat.vst_ino))
        }
    }

    /// Everything one of the system's lists holds, asked again with more room for as long as it comes back full.
    private static func list<Element>(of _: Element.Type, fill: (UnsafeMutableRawPointer?, Int32) -> Int32) -> [Element] {
        let stride = MemoryLayout<Element>.stride
        var room = max(64, Int(fill(nil, 0)) / stride + 32)
        while true {
            let found = [Element](unsafeUninitializedCapacity: room) { buffer, count in
                count = max(0, Int(fill(buffer.baseAddress, Int32(room * stride))) / stride)
            }
            if found.count < room { return found }
            room *= 2
        }
    }
}
#endif
