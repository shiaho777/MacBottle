//
//  PinAddView.swift
//  MacBottle
//
//  This file is part of Whisky.
//
//  Whisky is free software: you can redistribute it and/or modify it under the terms
//  of the GNU General Public License as published by the Free Software Foundation,
//  either version 3 of the License, or (at your option) any later version.
//
//  Whisky is distributed in the hope that it will be useful, but WITHOUT ANY WARRANTY;
//  without even the implied warranty of MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.
//  See the GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License along with Whisky.
//  If not, see https://www.gnu.org/licenses/.
//

import SwiftUI
import MacBottleKit

struct PinAddView: View {
    let bottle: Bottle
    @State private var showingSheet = false

    var body: some View {
        Button {
            showingSheet = true
        } label: {
            VStack(spacing: 10) {
                AppIconTile(systemImage: "plus", size: 52)
                Text("pin.add")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(AppColor.ink)
                    .lineLimit(2, reservesSpace: true)
            }
            .frame(width: 104, height: 110)
            .padding(10)
            .appCard()
        }
        .buttonStyle(BounceButtonStyle(.card))
        .sheet(isPresented: $showingSheet) {
            PinCreationView(bottle: bottle)
        }
    }
}

#Preview {
    PinAddView(bottle: Bottle(bottleUrl: URL(filePath: "")))
}
