//
//  NativeJavaTests.swift
//  MacBottleKit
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

import XCTest
@testable import MacBottleKit

final class NativeJavaTests: XCTestCase {
    private var workDir: URL!

    override func setUp() {
        super.setUp()
        workDir = FileManager.default.temporaryDirectory
            .appending(path: "native-java-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: workDir)
        super.tearDown()
    }

    private func makeEmbeddedJarExe(prefixBytes: Int = 4096) throws -> URL {
        let payload = workDir.appending(path: "payload")
        try FileManager.default.createDirectory(at: payload, withIntermediateDirectories: true)
        try Data("hello from the jar".utf8).write(to: payload.appending(path: "hello.txt"))
        let jar = workDir.appending(path: "payload.jar")
        let zip = try ProcessRunner.runSync(
            executable: URL(fileURLWithPath: "/usr/bin/zip"),
            arguments: ["-q", "-r", jar.path(percentEncoded: false), "hello.txt"],
            currentDirectory: payload
        )
        XCTAssertEqual(zip.exitCode, 0)

        var exe = Data(repeating: 0x90, count: prefixBytes)
        exe.append(try Data(contentsOf: jar))
        let url = workDir.appending(path: "Launcher.exe")
        try exe.write(to: url)
        return url
    }

    func testFindsAndExtractsEmbeddedJar() throws {
        let exe = try makeEmbeddedJarExe()
        XCTAssertTrue(EmbeddedJarExtractor.hasEmbeddedJar(at: exe))

        let destination = workDir.appending(path: "extracted.jar")
        try EmbeddedJarExtractor.extractJar(from: exe, to: destination)
        let listing = try ProcessRunner.runSync(
            executable: URL(fileURLWithPath: "/usr/bin/unzip"),
            arguments: ["-l", destination.path(percentEncoded: false)]
        )
        XCTAssertEqual(listing.exitCode, 0)
        XCTAssertTrue(listing.standardOutputString.contains("hello.txt"))
    }

    func testEmbeddedJarSkipsTrailingWrapperData() throws {
        let exe = try makeEmbeddedJarExe()
        let original = try XCTUnwrap(EmbeddedJarExtractor.embeddedJarRange(at: exe))
        let handle = try FileHandle(forWritingTo: exe)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data([0x50, 0x4b, 0x05, 0x06]))
        try handle.close()
        XCTAssertEqual(try EmbeddedJarExtractor.embeddedJarRange(at: exe), original)
    }

    func testPlainExecutableHasNoEmbeddedJar() throws {
        let url = workDir.appending(path: "Game.exe")
        try Data(repeating: 0x4D, count: 2048).write(to: url)
        XCTAssertFalse(EmbeddedJarExtractor.hasEmbeddedJar(at: url))
        XCTAssertThrowsError(try EmbeddedJarExtractor.extractJar(from: url, to: workDir.appending(path: "x.jar")))
    }

    func testDiscoversJdksAndPrefersTheNewest() throws {
        let root = workDir.appending(path: "JavaVirtualMachines")
        try makeFakeJDK(named: "temurin-17.jdk", version: "17.0.2")
        try makeFakeJDK(named: "corretto-21.jdk", version: "21.0.9")

        let runtimes = MacJavaRuntimeLocator.runtimes(
            environment: [:],
            searchRoots: [root]
        )
        XCTAssertEqual(runtimes.map(\.version), ["21.0.9", "17.0.2"])
        XCTAssertEqual(
            MacJavaRuntimeLocator.preferred(environment: [:], searchRoots: [root])?.version,
            "21.0.9"
        )
    }

    func testPrefersNativeArchitectureOnAppleSilicon() throws {
        let root = workDir.appending(path: "JavaVirtualMachines")
        let arm = try makeFakeJDK(named: "arm.jdk", version: "17", architecture: "aarch64")
        let intel = try makeFakeJDK(named: "intel.jdk", version: "21", architecture: "x86_64")
        XCTAssertEqual(MacJavaRuntimeLocator.runtime(at: intel)?.version, "21")
        XCTAssertEqual(MacJavaRuntimeLocator.runtimes(environment: [:], searchRoots: [], pinnedHome: intel).count, 1)
        let preferred = MacJavaRuntimeLocator.preferred(environment: [:], searchRoots: [root])
        #if arch(arm64)
        XCTAssertEqual(preferred?.home.path, arm.resolvingSymlinksInPath().path)
        #else
        XCTAssertEqual(preferred?.home.path, intel.resolvingSymlinksInPath().path)
        #endif
        XCTAssertEqual(MacJavaRuntimeLocator.runtime(at: arm)?.architecture, "aarch64")
    }

    func testVersionRankHandlesLegacyOneDotEight() {
        XCTAssertGreaterThan(
            MacJavaRuntimeLocator.versionRank("21.0.9"),
            MacJavaRuntimeLocator.versionRank("1.8.0_442")
        )
        XCTAssertGreaterThan(
            MacJavaRuntimeLocator.versionRank("17.0.2"),
            MacJavaRuntimeLocator.versionRank("11.0.20")
        )
    }

    func testLauncherRunsJavaWithJarAndLogsOutput() throws {
        let home = try makeFakeJDK(named: "fake.jdk", version: "21.0.9")
        let runtime = MacJavaRuntime(home: home, version: "21.0.9")
        let jar = workDir.appending(path: "app.jar")
        try Data().write(to: jar)

        let launch = try NativeJavaLauncher.launch(
            jar: jar,
            runtime: runtime,
            workingDirectory: workDir,
            bundleID: "app.macbottle.tests"
        )
        launch.process.waitUntilExit()
        XCTAssertEqual(launch.process.terminationStatus, 0)

        let log = try String(contentsOf: launch.logFile, encoding: .utf8)
        XCTAssertTrue(log.contains("-jar"))
        XCTAssertTrue(log.contains(jar.lastPathComponent))
        try? FileManager.default.removeItem(at: NativeJavaLauncher.logDirectory(bundleID: "app.macbottle.tests"))
    }

    func testIdleHeapReclaimRequiresCompatibleRuntime() throws {
        let home = try makeFakeJDK(named: "hotspot.jdk", version: "17.0.20")
        let server = home.appending(path: "lib/server", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: server, withIntermediateDirectories: true)
        try Data().write(to: server.appending(path: "libjvm.dylib"))

        XCTAssertTrue(MacJavaRuntime(home: home, version: "17.0.20").supportsIdleHeapReclaim)
        XCTAssertFalse(MacJavaRuntime(home: home, version: "11.0.32").supportsIdleHeapReclaim)
        XCTAssertFalse(MacJavaRuntime(home: workDir, version: "21.0.9").supportsIdleHeapReclaim)
        XCTAssertFalse(MacJavaRuntime(home: home, version: "11.0.32").supportsGCWorkerLimit)
        XCTAssertFalse(MacJavaRuntime(home: workDir, version: "21.0.9").supportsGCWorkerLimit)
    }

    func testStartupArchivePublishesOneConcurrentResultAndTracksDependencies() throws {
        let home = try makeFakeJDK(named: "hotspot.jdk", version: "21.0.9")
        let server = home.appending(path: "lib/server", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: server, withIntermediateDirectories: true)
        for name in ["libjvm.dylib", "classes.jsa"] {
            try Data().write(to: server.appending(path: name))
        }
        let dependency = try archive("library", files: ["sample.txt": Data("hello".utf8)])
        let manifest = "Manifest-Version: 1.0\r\nMain-Class: App\r\nClass-Path: library.jar\r\n\r\n"
        let jar = try archive("app", files: ["META-INF/MANIFEST.MF": Data(manifest.utf8)])
        let cache = workDir.appending(path: "cache", directoryHint: .isDirectory)
        func prepare() throws -> NativeJavaStartupArchive {
            let runtime = MacJavaRuntime(home: home, version: "21.0.9", architecture: "arm64")
            return try XCTUnwrap(NativeJavaStartupArchive.prepare(jar: jar, target: jar, runtime: runtime,
                                                                 options: ["-Xms64M"], root: cache))
        }
        let first = try prepare()
        let second = try prepare()
        let firstPending = try XCTUnwrap(first.pending)
        let secondPending = try XCTUnwrap(second.pending)
        XCTAssertNotEqual(firstPending, secondPending)
        XCTAssertEqual(first.archive, second.archive)
        var bytes = Data([0xa8, 0xab, 0x0b, 0xf0])
        bytes.append(Data(repeating: 0, count: 4096))
        try bytes.write(to: firstPending)
        try bytes.write(to: secondPending)
        first.finish(exitCode: 0)
        second.finish(exitCode: 0)
        XCTAssertNil(try prepare().pending)

        bytes[bytes.count - 1] = 1
        try bytes.write(to: second.archive, options: .atomic)
        let rebuilt = try prepare()
        XCTAssertNotNil(rebuilt.pending)
        rebuilt.finish(exitCode: 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.archive.path))

        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 5)],
                                              ofItemAtPath: dependency.path)
        let updated = try prepare()
        XCTAssertNotEqual(updated.archive, first.archive)
        updated.finish(exitCode: 1)
    }

    func testGraphicsRequirementsFollowFoldedManifestAndSelectedArchitecture() throws {
        let main = entryClass(references: [("org/lwjgl/glfw/GLFW", "glfwInit")])
        let launcher = try archive("app", files: [
            "META-INF/MANIFEST.MF": Data("Main-Class: Game\r\nClass-Path: gra\r\n phics.jar\r\n\r\n".utf8),
            "Game.class": main
        ])
        let arm = MacJavaRuntime(home: workDir, version: "21", architecture: "aarch64")
        let intel = MacJavaRuntime(home: workDir, version: "17", architecture: "x86_64")
        let original = JavaGameCompatibility.inspect(jar: launcher)
        XCTAssertTrue(original.usesGLFW)
        XCTAssertEqual(original.minimumJava, 17)
        XCTAssertFalse(original.supports(MacJavaRuntime(home: workDir, version: "1.8.0_412")))
        XCTAssertEqual(original.missingLibraries(for: arm), ["liblwjgl.dylib", "libglfw.dylib"])
        _ = try archive("graphics", files: ["macos/x64/org/lwjgl/liblwjgl.dylib": Data([1]),
                                            "macos/x64/org/lwjgl/glfw/libglfw.dylib": Data([2])])
        let report = JavaGameCompatibility.inspect(jar: launcher)
        XCTAssertEqual(report.missingLibraries(for: intel), [])
        XCTAssertEqual(report.missingLibraries(for: arm), original.missingLibraries(for: arm))
        XCTAssertEqual(report.preferred(in: [arm, intel]), intel)
        let flags = report.graphicsArguments(runtime: intel, environment: [:])
        XCTAssertTrue(flags.contains("-XstartOnFirstThread"))
        let user = ["JDK_JAVA_OPTIONS": "-XstartOnFirstThread -Dorg.lwjgl.system.SharedLibraryExtractPath=/custom"]
        XCTAssertEqual(report.graphicsArguments(runtime: intel, environment: user), [])
    }

    func testAnalyzesSignedManifestMainSectionAndReportsWindowsOnlyJNI() throws {
        let main = entryClass(references: [("java/lang/System", "loadLibrary")])
        let manifest = "Main-Class: Game\r\n\r\n" + String(repeating: "Name: ignored\r\n\r\n", count: 20_000)
        let jar = try archive("jni", files: ["META-INF/MANIFEST.MF": Data(manifest.utf8),
                                              "Game.class": main, "windows/gamecodec.dll": Data([1])])
        let report = JavaGameCompatibility.inspect(jar: jar)
        XCTAssertEqual(report.hasMainClass, true)
        XCTAssertEqual(report.minimumJava, 17)
        XCTAssertEqual(report.windowsLibraries, ["gamecodec.dll"])
        XCTAssertFalse(report.usesGLFW)
        let assets = try archive("assets", files: ["icon.png": Data([1])])
        XCTAssertEqual(JavaGameCompatibility.inspect(jar: assets).hasMainClass, false)
    }

    func testIncompatibleGraphicsClassifierIsReported() throws {
        let main = entryClass(references: [("org/lwjgl/glfw/GLFW", "glfwInit")])
        let jar = try archive("versions", files: [
            "META-INF/MANIFEST.MF": Data("Main-Class: Game\nClass-Path: bindings.jar natives.jar\n".utf8),
            "Game.class": main
        ])
        let fields = "Implementation-Title: lwjgl-glfw\nSpecification-Version: "
        _ = try archive("bindings", files: ["META-INF/MANIFEST.MF": Data((fields + "3.3.6\n").utf8),
                                             "org/lwjgl/glfw/GLFW.class": Data([1])])
        _ = try archive("natives", files: ["META-INF/MANIFEST.MF": Data((fields + "3.3.4\n").utf8),
                                            "macos/arm64/org/lwjgl/glfw/libglfw.dylib": Data([2])])
        let runtime = MacJavaRuntime(home: workDir, version: "21", architecture: "aarch64")
        XCTAssertTrue(JavaGameCompatibility.inspect(jar: jar).missingLibraries(for: runtime).contains("libglfw.dylib"))
    }

    func testDesktopLauncherDoesNotChangeChildOrToolkitThreadPolicy() throws {
        let main = entryClass(references: [("org/lwjgl/glfw/GLFW", "glfwInit"), ("javax/swing/JFrame", "<init>")])
        let jar = try archive("desktop", files: ["META-INF/MANIFEST.MF": Data("Main-Class: Desktop\n".utf8),
                                                 "Desktop.class": main])
        let report = JavaGameCompatibility.inspect(jar: jar)
        XCTAssertEqual(report.minimumJava, 17)
        XCTAssertFalse(report.usesGLFW)
        XCTAssertTrue(report.graphicsArguments(runtime: .init(home: workDir, version: "17"), environment: [:]).isEmpty)
    }

    private func archive(_ name: String, files: [String: Data]) throws -> URL {
        let directory = workDir.appending(path: name)
        for (path, data) in files {
            let file = directory.appending(path: path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try data.write(to: file)
        }
        let jar = workDir.appending(path: name + ".jar")
        let zip = try ProcessRunner.runSync(executable: URL(filePath: "/usr/bin/zip"),
                                            arguments: ["-q", "-r", jar.path, "."], currentDirectory: directory)
        XCTAssertEqual(zip.exitCode, 0)
        return jar
    }

    private func entryClass(references: [(String, String)]) -> Data {
        var bytes = Data([0xca, 0xfe, 0xba, 0xbe, 0, 0, 0, 61, 0, UInt8(1 + references.count * 6)])
        for (index, ref) in references.enumerated() {
            let first = UInt8(index * 6 + 1)
            for text in [ref.0, ref.1, "()V"] {
                bytes.append(contentsOf: [1, 0, UInt8(text.utf8.count)])
                bytes.append(contentsOf: text.utf8)
            }
            bytes.append(contentsOf: [7, 0, first, 12, 0, first + 1, 0, first + 2, 10, 0, first + 3, 0, first + 4])
        }
        return bytes
    }

    private func makeFakeJDK(named name: String, version: String, architecture: String = "") throws -> URL {
        let home = workDir
            .appending(path: "JavaVirtualMachines")
            .appending(path: name)
            .appending(path: "Contents")
            .appending(path: "Home")
        try FileManager.default.createDirectory(
            at: home.appending(path: "bin"),
            withIntermediateDirectories: true
        )
        try "JAVA_VERSION=\"\(version)\"\nOS_ARCH=\"\(architecture)\"\n".write(
            to: home.appending(path: "release"),
            atomically: true,
            encoding: .utf8
        )
        let java = home.appending(path: "bin/java")
        try "#!/bin/sh\necho \"$@\"\n".write(to: java, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: java.path)
        return home
    }
}
