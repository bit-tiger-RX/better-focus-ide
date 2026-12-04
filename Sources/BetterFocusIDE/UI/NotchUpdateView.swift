// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 BetterFocusIDE

import SwiftUI

/// 正式版更新卡片。没有图钉，不自动收起。
struct NotchUpdateView: View {
    @ObservedObject var controller: UpdateController
    var onUpdate: () -> Void
    var onLater: () -> Void
    var onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(controller.title)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(1)
            Text(controller.subtitle)
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(2)
            if controller.phase != .downloading && controller.phase != .installing {
                ScrollView {
                    Text(controller.offer?.notes ?? "")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.78))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(height: 96)
            }
            buttons
        }
        .padding(.horizontal, CGFloat(Settings.shared.cardInset))
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var buttons: some View {
        if controller.phase == .installing {
            EmptyView()
        } else if controller.phase == .downloading {
            actionButton("取消", action: onCancel)
        } else if controller.canInstall {
            HStack(spacing: 8) {
                actionButton("更新", action: onUpdate)
                actionButton("稍后", action: onLater)
            }
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Text("请先把 BetterFocusIDE 放进「应用程序」再更新")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.7))
                    .fixedSize(horizontal: false, vertical: true)
                actionButton("稍后", action: onLater)
            }
        }
    }

    private func actionButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 28)
                .background {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color.white.opacity(0.001))
                }
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .liquidGlass(.rounded(14), variant: .clear,
                             tint: Color(red: 0.29, green: 0.62, blue: 1.0),
                             interactive: false,
                             fallback: Color(red: 0.29, green: 0.62, blue: 1.0).opacity(0.7))
        }
        .buttonStyle(.plain)
    }
}
