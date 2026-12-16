//  BootTrace.swift
//  启动链路打点：记录从进程启动到首屏可用的关键节点耗时，仅 DEBUG 生效、无额外开销。

import Foundation

enum BootTrace {

    /// 最早可执行时刻（首次访问本类型时的静态初始化）
    private static let start: CFAbsoluteTime = CFAbsoluteTimeGetCurrent()

    private static var last: CFAbsoluteTime = start

    /// 记录一个节点，输出「距启动时间」与「距上一节点耗时」
    static func mark(_ name: String) {
        #if DEBUG
        let now = CFAbsoluteTimeGetCurrent()
        let total = (now - start) * 1000
        let step = (now - last) * 1000
        last = now
        print(String(format: "[Boot] %7.1fms  (+%6.1fms)  %@", total, step, name))
        #endif
    }
}
