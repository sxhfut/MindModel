import Foundation

// `mm-anim` 的入口。智能体调的就是它（经 ~/.mindmodel/bin/mindmodel-anim 转手）。
//
// 为什么单独编译成一个可执行文件而不是塞进 App 的命令行参数：
// App 是 SwiftUI 的，启动要走 NSApplication；而这条命令是在 dsh 的 bash 里
// 同步跑几十秒的子进程，不该把窗口拉起来，也不该受主线程影响。
// 逻辑全在 Sources/Animation.swift（只用 Foundation），这里只做转发。
exit(Animation.main(Array(CommandLine.arguments.dropFirst())))
