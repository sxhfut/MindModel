import SwiftUI
import AppKit

// MARK: - 生图页

/// 「生图」页签。与「对话」页的分工要说清：对话页的模型只做文本与看图理解，
/// 没有任何文生图能力；真正出图的是 diffusion 栈，走的是另一套权重与另一个运行时。
struct ImageGenView: View {
    @EnvironmentObject var s: AppState
    @ObservedObject var st: ImageGenState

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            runtimeCard
            tierLegend
            modelList
            if ImgRuntime.isComplete(st.selected) {
                generatePanel
            } else {
                incompleteHint
            }
            if st.running || !st.outputs.isEmpty || st.error != nil {
                outputPanel
            }
        }
        .onAppear {
            st.refreshRuntime()
            st.seedDefaultsIfNeeded()
        }
    }

    // MARK: 运行时

    private var runtimeCard: some View {
        Card {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text("生图运行时").font(.system(size: 14, weight: .semibold))
                        if let v = st.runtimeVersion {
                            Badge(text: "stable-diffusion.cpp", color: T.good)
                            Text(v).font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(.secondary)
                        } else {
                            Badge(text: "未就绪", color: T.bad)
                        }
                    }
                    if let p = st.runtimePath {
                        Text(p).font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary).textSelection(.enabled).lineLimit(1)
                    } else {
                        Text("找不到 sd-cli。运行 ./build.sh 会把它一起编译并塞进应用包；也可手动放到 ~/Downloads/MindModel/rt/。")
                            .font(.system(size: 12)).foregroundStyle(T.warn)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 4) {
                    Text("为什么不用 ComfyUI").font(.system(size: 12, weight: .medium))
                    Text("ComfyUI 是一条 Python + torch 依赖链（约 2.5 GB），启动几十秒，且要单独维护节点包。sd.cpp 是单个二进制，Apple Silicon 上直接走 Metal。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 320, alignment: .trailing)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: 语义说明

    private var tierLegend: some View {
        Card {
            VStack(alignment: .leading, spacing: 7) {
                Text("「去审查」有三种完全不同的做法，效果差一个数量级")
                    .font(.system(size: 13, weight: .semibold))
                Text("社区仓库标题一律写 uncensored，但多数只改了文本编码器、甚至什么都没改。本页把层级直接标在模型上。")
                    .font(.system(size: 12)).foregroundStyle(.secondary)
                ForEach(ImgTier.allCases, id: \.self) { t in
                    HStack(alignment: .top, spacing: 8) {
                        Badge(text: t.label, color: t.color).frame(width: 108, alignment: .leading)
                        Text(t.hint).font(.system(size: 12)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    // MARK: 模型清单

    private var modelList: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .bottom) {
                SectionHead(title: "可下载的生图模型",
                            sub: "体积为 HuggingFace API 实测值；组件按整套计，共用的编码器不会重复下载")
                Spacer()
                HStack(spacing: 6) {
                    Text("下载源").font(.system(size: 12)).foregroundStyle(.secondary)
                    if s.snapshot {
                        Text((ImgComponent.Source(rawValue: st.dlSource) ?? .mirror).label)
                            .font(.system(size: 11))
                    } else {
                        Picker("", selection: $st.dlSource) {
                            ForEach(ImgComponent.Source.allCases, id: \.rawValue) { src in
                                Text(src.label).tag(src.rawValue)
                            }
                        }
                        .labelsHidden().controlSize(.small).frame(width: 190)
                    }
                }
            }
            // 去审查仓库是这个应用的立身之本，而国内镜像会以「内容政策」直接拒绝它们。
            // 这条提示是必须的：否则用户只看到「体积不符」，会以为是文件坏了或网络差。
            if let f = st.noteMirrorFallback {
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: 11)).foregroundStyle(T.warn)
                    Text("\(f)：国内镜像以内容政策拒绝了该仓库（HTTP 403），已自动改走 HuggingFace 官方直连。去审查类仓库普遍如此，属预期行为。")
                        .font(.system(size: 11)).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(ImgCatalog.all) { m in
                modelRow(m)
            }
        }
    }

    private func modelRow(_ m: ImgModel) -> some View {
        let ready = ImgRuntime.readyCount(m)
        let total = m.components.count
        let isSel = st.selectedID == m.id
        // 只有「还没到 1」才算在下载。进度字典在完成后保留 1.0 用于展示，
        // 若用 != nil 判断，下完之后按钮会一直消失、只剩空标签。
        let downloading = m.components.contains { (st.dlProgress[$0.id] ?? 1) < 1 }
        return Card {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    Image(systemName: isSel ? "largecircle.fill.circle" : "circle")
                        .foregroundStyle(isSel ? T.accent : Color.secondary)
                    Text(m.title).font(.system(size: 14, weight: .semibold))
                    Badge(text: m.tier.label, color: m.tier.color)
                    Badge(text: m.license, color: m.commercialUse ? T.good : T.warn)
                    Text(m.totalText).font(.system(size: 12, design: .rounded))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("组件 \(ready)/\(total)").font(.system(size: 12))
                        .foregroundStyle(ready == total ? T.good : .secondary)
                    if downloading {
                        Text(st.dlLabel + (st.dlSpeed.isEmpty ? "" : " · \(st.dlSpeed)"))
                            .font(.system(size: 11)).foregroundStyle(T.accent).lineLimit(1)
                    } else if ready == total {
                        Button(isSel ? "已选" : "用这套") { st.select(m) }
                            .buttonStyle(.bordered).controlSize(.small)
                            .disabled(isSel)
                    } else if m.merge != nil {
                        // 这套的去噪器不可能下载——只能下原料。按钮语义必须跟着改，
                        // 否则「下载整套」会让人一直等一个永远不会出现的文件。
                        Button("下载合并原料") { st.select(m); st.downloadAll(m) }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                    } else {
                        Button("下载整套") { st.select(m); st.downloadAll(m) }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                    }
                }
                Text(m.note).font(.system(size: 12)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                // 组件逐条列出：用户要能看见到底在下载什么，而不是一个「10 GB」的黑箱
                HStack(spacing: 12) {
                    ForEach(m.components) { c in
                        HStack(spacing: 4) {
                            Image(systemName: ImgRuntime.isReady(c, model: m) ? "checkmark.circle.fill" : "circle.dashed")
                                .font(.system(size: 10))
                                .foregroundStyle(ImgRuntime.isReady(c, model: m) ? T.good : Color.secondary)
                            Text(c.localArtifact ? "\(c.role.label) \(c.sizeText)（本机）" : "\(c.role.label) \(c.sizeText)")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                            if let p = st.dlProgress[c.id], p < 1 {
                                Text(String(format: "%.0f%%", p * 100)).font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(T.accent)
                            } else if let t = st.dlStatus[c.id] {
                                Text(t).font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(T.warn)
                            }
                        }
                        .help(c.localArtifact ? "本机合并产物，不存在于任何仓库" : "\(c.repo)/\(c.path)")
                    }
                    Spacer()
                }
                if m.merge != nil {
                    mergeBar(m)
                }
                if isSel {
                    Text(m.evidence).font(.system(size: 11)).foregroundStyle(.tertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { st.select(m) }
        }
    }

    /// 合并入口。「彻底版」这套权重没有现成 GGUF，只能由原料在本机合出来，
    /// 所以下载齐原料后还要单独一步——不能假装它是一次下载。
    private func mergeBar(_ m: ImgModel) -> some View {
        let art = m.components.first { $0.localArtifact }
        let inputs = m.components.filter { !$0.localArtifact }
        let inputsReady = inputs.allSatisfy { ImgRuntime.isReady($0, model: m) }
        let done = art.map { ImgRuntime.isReady($0, model: m) } ?? false
        let hasRuntime = st.runtimePath != nil || ImgRuntime.binaryPath() != nil
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: done ? "checkmark.seal.fill" : "arrow.triangle.merge")
                    .font(.system(size: 11))
                    .foregroundStyle(done ? T.good : T.accent)
                Text(done
                     ? "本机产物已就绪：\(art?.fileName ?? "")"
                     : "这套没有现成 GGUF：要由原料在本机合并（两步，约 3–4 分钟，中途临时占用约 9.5 GB）")
                    .font(.system(size: 11)).foregroundStyle(done ? Color.secondary : T.accent)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer()
                if st.merging {
                    ProgressView().controlSize(.small)
                    Text(st.mergeStage).font(.system(size: 11)).foregroundStyle(T.accent).lineLimit(1)
                    Text("\(st.mergeSeconds)s").font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                    Button("取消") { st.cancelMerge() }.controlSize(.small)
                } else if done {
                    Button("重新合并") { st.mergeModel(m) }
                        .buttonStyle(.bordered).controlSize(.small)
                        .disabled(!hasRuntime || !inputsReady)
                } else {
                    Button("合并生成权重") { st.select(m); st.mergeModel(m) }
                        .buttonStyle(.borderedProminent).controlSize(.small)
                        .disabled(!hasRuntime || !inputsReady)
                }
            }
            if st.merging || !st.mergeLog.isEmpty {
                ScrollView {
                    Text(st.mergeLog)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 110)
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.04)))
            }
        }
    }

    /// 组件不齐时不出图。半套权重喂给 sd-cli 只会得到一个看不出所以然的报错，
    /// 不如直接把「还缺什么、点哪里」说清楚。
    private var incompleteHint: some View {
        let m = st.selected
        let missing = m.components.filter { !ImgRuntime.isReady($0, model: m) }
        return Card {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "arrow.down.circle").foregroundStyle(T.accent)
                VStack(alignment: .leading, spacing: 4) {
                    Text("「\(m.title)」还缺 \(missing.count) 个组件，下载完整套后这里会出现出图参数")
                        .font(.system(size: 13, weight: .medium))
                    Text(missing.map {
                        // 本机产物没有仓库路径可给，硬写一个 local/merge 只会误导。
                        $0.localArtifact
                            ? "\($0.role.label)：本机合并产物（尚未生成，见清单里的「合并生成权重」）"
                            : "\($0.role.label)：\($0.repo)/\($0.path)　\($0.sizeText)"
                    }.joined(separator: "\n"))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("下载整套（\(m.components.filter { !ImgRuntime.isReady($0, model: m) }.reduce(Int64(0)) { $0 + $1.bytes } / 1_000_000_000) GB）") {
                    st.downloadAll(m)
                }
                .buttonStyle(.borderedProminent).controlSize(.small)
            }
        }
    }

    // MARK: 生成

    private var generatePanel: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("出图").font(.system(size: 15, weight: .semibold))
                    Text(st.selected.title).font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    if st.running {
                        Button("取消") { st.cancel() }.buttonStyle(.bordered).controlSize(.small)
                    } else {
                        Button("生成") { st.generate() }
                            .buttonStyle(.borderedProminent).controlSize(.small)
                            .disabled(st.runtimePath == nil)
                    }
                }

                // ImageRenderer 会把 NSTextView / NSTextField 画成黄色占位块，
                // 截图模式下必须换成等高的静态文本，否则视觉回归图全是黄块。
                if s.snapshot {
                    Text(st.prompt.isEmpty
                         ? "描述画面。中英文都可，Qwen-Image 系列图内文字渲染较强，可直接写要出现在画面里的文字。"
                         : st.prompt)
                        .font(.system(size: 13))
                        .foregroundStyle(st.prompt.isEmpty ? .tertiary : .primary)
                        .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(T.line, lineWidth: 0.7))
                } else {
                    TextEditor(text: $st.prompt)
                        .font(.system(size: 13))
                        .frame(height: 64)
                        .padding(6)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(T.line, lineWidth: 0.7))
                        .overlay(alignment: .topLeading) {
                            if st.prompt.isEmpty {
                                Text("描述画面。中英文都可，Qwen-Image 系列图内文字渲染较强，可直接写要出现在画面里的文字。")
                                    .font(.system(size: 12)).foregroundStyle(.tertiary)
                                    .padding(.horizontal, 11).padding(.vertical, 13)
                                    .allowsHitTesting(false)
                            }
                        }
                }

                // 档位：把「尺寸 × 步数」的取舍显式化。整组参数仍可手改，
                // 预设只是把常见的三种用法摆在明面上。
                HStack(spacing: 8) {
                    Text("档位").font(.system(size: 12)).foregroundStyle(.secondary)
                    ForEach(ImageGenState.Preset.allCases, id: \.self) { p in
                        let on = st.preset == p
                        Button(p.rawValue) { st.apply(p, for: st.selected) }
                            .buttonStyle(.plain)
                            .font(.system(size: 12, weight: on ? .semibold : .regular))
                            .foregroundStyle(on ? T.accent : Color.primary.opacity(0.75))
                            .padding(.horizontal, 9).padding(.vertical, 4)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(on ? T.accent.opacity(0.16) : Color.primary.opacity(0.05)))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(on ? T.accent.opacity(0.35) : Color.clear, lineWidth: 0.7))
                    }
                    if let m = st.measured, let est = st.estimatedSeconds {
                        Text(String(format: "实测 %d² 时 %.1f s/步 → 本档约 %.1f 分钟",
                                    m.px, m.secPerStep, est / 60))
                            .font(.system(size: 11)).foregroundStyle(.tertiary)
                    }
                    Spacer()
                }

                HStack(spacing: 14) {
                    stepperField("宽", value: Binding(
                        get: { st.options.width },
                        set: { st.options.width = $0; st.options.align(multiple: st.selected.family.sizeMultiple) }
                    ), step: st.selected.family.sizeMultiple)
                    stepperField("高", value: Binding(
                        get: { st.options.height },
                        set: { st.options.height = $0; st.options.align(multiple: st.selected.family.sizeMultiple) }
                    ), step: st.selected.family.sizeMultiple)
                    stepperField("步数", value: $st.options.steps, step: 1)
                    HStack(spacing: 5) {
                        Text("引导").font(.system(size: 12)).foregroundStyle(.secondary)
                        if s.snapshot {
                            numChip(String(format: "%.1f", st.options.cfg), width: 48)
                        } else {
                            TextField("", value: $st.options.cfg, format: .number.precision(.fractionLength(1)))
                                .frame(width: 48).textFieldStyle(.roundedBorder)
                        }
                    }
                    stepperField("张数", value: $st.options.batch, step: 1)
                    HStack(spacing: 5) {
                        Text("采样").font(.system(size: 12)).foregroundStyle(.secondary)
                        if s.snapshot {
                            numChip(st.options.sampler, width: 84)
                        } else {
                            Picker("", selection: $st.options.sampler) {
                                // 只列实测过或同族的常用项，不做全量堆砌：
                                // 调度器/采样器组合里有一半在这族模型上没验证过。
                                ForEach(ImageGenState.samplers, id: \.self) { v in
                                    Text(v).tag(v)
                                }
                            }
                            .labelsHidden().controlSize(.small).frame(width: 104)
                        }
                    }
                    if s.snapshot {
                        HStack(spacing: 4) {
                            Image(systemName: st.options.hiresScale > 1 ? "checkmark.square.fill" : "square")
                                .font(.system(size: 11))
                            Text("高清重绘").font(.system(size: 12))
                        }
                    } else {
                        Toggle("高清重绘", isOn: Binding(
                            get: { st.options.hiresScale > 1 },
                            set: { st.options.hiresScale = $0 ? 2.0 : 0 }
                        ))
                        .toggleStyle(.checkbox).font(.system(size: 12))
                        .help("先按当前尺寸构图，再把 latent 放大 2 倍、用 0.5 强度重绘一遍补细节。比单纯加步数更能加细节，代价约多一半时间。")
                    }
                    if s.snapshot {
                        HStack(spacing: 4) {
                            Image(systemName: st.offloadToCPU ? "checkmark.square.fill" : "square")
                                .font(.system(size: 11))
                            Text("权重常驻").font(.system(size: 12))
                        }
                    } else {
                        Toggle("权重常驻", isOn: $st.offloadToCPU)
                            .toggleStyle(.checkbox).font(.system(size: 12))
                            .help("勾选后把权重放在内存、按需搬入显存（更像官方示例）；统一内存机器上不勾通常更快。")
                    }
                    Spacer()
                }

                HStack(spacing: 10) {
                    Text("种子").font(.system(size: 12)).foregroundStyle(.secondary)
                    if s.snapshot {
                        numChip("\(st.options.seed)", width: 90)
                    } else {
                        TextField("", value: $st.options.seed, format: .number)
                            .frame(width: 90).textFieldStyle(.roundedBorder)
                    }
                    Button("随机") { st.options.seed = Int.random(in: 0...2_000_000_000) }
                        .buttonStyle(.bordered).controlSize(.small)
                    Text(st.options.seed < 0 ? "每次不同" : "固定可复现")
                        .font(.system(size: 11)).foregroundStyle(.tertiary)
                    Spacer()
                    Text("尺寸需为 \(st.selected.family.sizeMultiple) 的倍数（该族 latent 对齐要求）")
                        .font(.system(size: 11)).foregroundStyle(.tertiary)
                }

                if let w = st.warmupNote, !st.running {
                    HStack(alignment: .top, spacing: 6) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.system(size: 10)).foregroundStyle(T.accent)
                        Text(w).font(.system(size: 11)).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                // 画质诊断：把「这张为什么会发软」直接说在参数旁边，
                // 而不是让人反复调种子碰运气。
                if !st.qualityNotes.isEmpty && !st.running {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(st.qualityNotes, id: \.self) { n in
                            HStack(alignment: .top, spacing: 6) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 10)).foregroundStyle(T.warn)
                                Text(n).font(.system(size: 11)).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(T.warn.opacity(0.08)))
                }

                if st.running || st.progress > 0 {
                    VStack(alignment: .leading, spacing: 4) {
                        ProgressView(value: st.progress)
                        HStack {
                            Text(st.status).font(.system(size: 12)).foregroundStyle(.secondary)
                            Spacer()
                            Text(String(format: "%.1fs", st.elapsed)).font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(.secondary)
                        }
                        if let b = st.costBreakdown {
                            Text(b).font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }

    private func stepperField(_ label: String, value: Binding<Int>, step: Int) -> some View {
        HStack(spacing: 5) {
            Text(label).font(.system(size: 12)).foregroundStyle(.secondary)
            if s.snapshot {
                numChip("\(value.wrappedValue)")
            } else {
                TextField("", value: value, format: .number)
                    .frame(width: 56).textFieldStyle(.roundedBorder)
                Stepper("", value: value, in: 64...4096, step: step)
                    .labelsHidden().controlSize(.mini)
            }
        }
    }

    /// 截图模式下的只读数值块，尺寸与 TextField 保持一致，避免版式跳动。
    private func numChip(_ text: String, width: CGFloat = 56) -> some View {
        Text(text)
            .font(.system(size: 12, design: .rounded))
            .frame(width: width, height: 21)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color.primary.opacity(0.06)))
    }

    // MARK: 结果

    private var outputPanel: some View {
        Card {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(st.status).font(.system(size: 13, weight: .medium))
                    Spacer()
                    if !st.outputs.isEmpty {
                        Button("在 Finder 中查看") { st.revealOutputs() }
                            .buttonStyle(.bordered).controlSize(.small)
                    }
                }
                if let e = st.error {
                    Text(e).font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(T.bad)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if !st.outputs.isEmpty {
                    HStack(spacing: 10) {
                        ForEach(st.outputs, id: \.self) { u in
                            if let img = NSImage(contentsOf: u) {
                                Image(nsImage: img)
                                    .resizable().scaledToFit()
                                    .frame(maxWidth: 260, maxHeight: 260)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(T.line, lineWidth: 0.7))
                            }
                        }
                        Spacer()
                    }
                }
                DisclosureGroup("引擎日志（最后 20 行）") {
                    Text(st.log.split(separator: "\n").suffix(20).joined(separator: "\n"))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
                }
                .font(.system(size: 12))
            }
        }
    }
}
