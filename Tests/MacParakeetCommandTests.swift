import AppKit
import XCTest
@testable import ParakeetTranscriber

final class MacParakeetCommandTests: XCTestCase {
    private let cli = URL(fileURLWithPath: "/opt/homebrew/bin/macparakeet-cli")
    private let input = URL(fileURLWithPath: "/tmp/a file.mp3")
    private let output = URL(fileURLWithPath: "/tmp/transcripts")

    func testModelSliderSnapsAndBoundsItsSelection() {
        for model in TranscriptionModel.allCases {
            XCTAssertEqual(TranscriptionModel.atSliderPosition(model.sliderPosition), model)
        }
        XCTAssertEqual(TranscriptionModel.atSliderPosition(1.6), .unified)
        XCTAssertEqual(TranscriptionModel.atSliderPosition(-100), .v2)
        XCTAssertEqual(TranscriptionModel.atSliderPosition(100), .whisperTurbo)
        XCTAssertEqual(TranscriptionModel.atSliderPosition(.nan), .default)
    }

    func testDefaultModelIsEnglishParakeetV2AtTheStartOfTheSlider() {
        XCTAssertEqual(TranscriptionModel.default, .v2)
        XCTAssertEqual(TranscriptionModel.default.sliderPosition, 0)
        let command = MacParakeetCommand.make(
            cliURL: cli,
            files: [input],
            outputDirectory: output,
            model: .default,
            performance: .fullSpeed
        )
        XCTAssertEqual(Array(command.arguments.suffix(2)), ["--parakeet-model", "v2"])
    }

    @MainActor
    func testNewStoreStartsOnTheDefaultModel() {
        XCTAssertEqual(TranscriptionStore().model, .default)
    }

    func testFullSpeedUsesCLIAndSelectedModel() {
        let command = MacParakeetCommand.make(
            cliURL: cli,
            files: [input],
            outputDirectory: output,
            model: .unified,
            performance: .fullSpeed
        )

        XCTAssertEqual(command.executableURL, cli)
        XCTAssertEqual(command.arguments.first, "transcribe")
        XCTAssertTrue(command.arguments.contains("/tmp/a file.mp3"))
        XCTAssertEqual(
            Array(command.arguments.drop(while: { $0 != "--format" }).prefix(2)),
            ["--format", "srt"]
        )
        XCTAssertEqual(Array(command.arguments.suffix(2)), ["--parakeet-model", "unified"])
    }

    func testSpeakerDetectionIsOnByDefaultAndCanBeTurnedOff() {
        func flag(_ speakerDetection: Bool?) -> String? {
            let command = speakerDetection.map {
                MacParakeetCommand.make(
                    cliURL: cli, files: [input], outputDirectory: output,
                    model: .v2, performance: .fullSpeed, speakerDetection: $0
                )
            } ?? MacParakeetCommand.make(
                cliURL: cli, files: [input], outputDirectory: output,
                model: .v2, performance: .fullSpeed
            )
            guard let index = command.arguments.firstIndex(of: "--speaker-detection") else { return nil }
            return command.arguments[index + 1]
        }
        XCTAssertEqual(flag(nil), "on")
        XCTAssertEqual(flag(true), "on")
        XCTAssertEqual(flag(false), "off")
    }

    @MainActor
    func testNewStoreDetectsSpeakers() {
        XCTAssertTrue(TranscriptionStore().speakerDetection)
    }

    func testEfficiencyUsesTaskPolicyWithoutShellQuoting() {
        let command = MacParakeetCommand.make(
            cliURL: cli,
            files: [input],
            outputDirectory: output,
            model: .v3,
            performance: .efficiency
        )

        XCTAssertEqual(command.executableURL.path, "/usr/sbin/taskpolicy")
        XCTAssertEqual(Array(command.arguments.prefix(3)), [
            "-b", cli.path, "transcribe"
        ])
        XCTAssertTrue(command.arguments.contains("/tmp/a file.mp3"))
    }

    func testEnglishAlternativeModelsUseTheirOwnEngineFlags() {
        let nemotron = MacParakeetCommand.make(
            cliURL: cli,
            files: [input],
            outputDirectory: output,
            model: .nemotronEnglish,
            performance: .fullSpeed
        )
        let whisper = MacParakeetCommand.make(
            cliURL: cli,
            files: [input],
            outputDirectory: output,
            model: .whisperTurbo,
            performance: .fullSpeed
        )

        XCTAssertEqual(
            Array(nemotron.arguments.suffix(4)),
            ["--engine", "nemotron", "--nemotron-model", "english-1120ms"]
        )
        XCTAssertEqual(
            Array(whisper.arguments.suffix(4)),
            ["--engine", "whisper", "--language", "en"]
        )
    }

    func testProgressCombinesBatchPositionWithLatestCLIValue() throws {
        let output = """
        [1/4] first.wav
        Transcribing... 99%
        [2/4] second.wav
        Transcribing... 50%
        """

        XCTAssertEqual(
            try XCTUnwrap(MacParakeetProgressParser.progress(in: output)),
            0.375,
            accuracy: 0.0001
        )
    }

    func testProgressHandlesFragmentedLinesAndCarriageReturns() throws {
        var parser = MacParakeetProgressParser()
        XCTAssertEqual(parser.consume(Data("[1/2] first.wav\rTranscribing... 5".utf8)), 0)
        XCTAssertEqual(try XCTUnwrap(parser.consume(Data("0%\r".utf8))), 0.25)
        XCTAssertNil(parser.consume(Data("Transcribing... 50%\r".utf8)))
        XCTAssertEqual(try XCTUnwrap(parser.consume(Data("[2/2] second.wav\nTranscribing... 50%".utf8))), 0.75)
        XCTAssertEqual(try XCTUnwrap(parser.consume(Data("\rTranscribing... 100%\n".utf8))), 1)
    }

    @MainActor
    func testQueueDeduplicatesWithinAndAcrossBatches() {
        let store = TranscriptionStore()
        store.add([input, input, URL(fileURLWithPath: "/tmp/readme.txt")])
        store.add([input, URL(fileURLWithPath: "/tmp/second.wav")])
        XCTAssertEqual(store.files, [input, URL(fileURLWithPath: "/tmp/second.wav")])
        store.remove(input)
        XCTAssertEqual(store.files.count, 1)
    }

    func testSupportedMediaMatchesCLIFormats() {
        for ext in SupportedMedia.extensions {
            XCTAssertTrue(SupportedMedia.contains(URL(fileURLWithPath: "/tmp/input.\(ext.uppercased())")))
        }
        XCTAssertFalse(SupportedMedia.contains(URL(fileURLWithPath: "/tmp/input.aiff")))
        XCTAssertFalse(SupportedMedia.contains(URL(string: "https://example.com/input.wav")!))
    }

    func testOutputPathsUseCLIResultsAndStayInsideDestination() {
        let output = "  → /tmp/transcripts/a file-2.srt\n  → /tmp/elsewhere/other.srt\nDone: 1 transcribed → /tmp/transcripts"
        XCTAssertEqual(MacParakeetService.transcriptURLs(in: output, outputDirectory: self.output),
                       [self.output.appendingPathComponent("a file-2.srt")])
    }

    func testCancellationBeforeProcessRegistrationPreventsLaunch() async throws {
        let service = MacParakeetService()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/touch")
        let marker = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        process.arguments = [marker.path]
        defer { try? FileManager.default.removeItem(at: marker) }
        let ready = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        let task = Task.detached {
            ready.signal()
            guard waitForSignal(proceed, seconds: 3) == .success else { throw MacParakeetError.failed("Test startup timed out") }
            try service.startProcess(process, run: process.run)
            process.waitUntilExit()
        }
        XCTAssertEqual(ready.wait(timeout: .now() + 2), .success)
        task.cancel()
        proceed.signal()
        do {
            try await task.value
            XCTFail("A cancelled task must not launch its process")
        } catch is CancellationError {
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testCancellationSerializesWithProcessLaunch() async throws {
        let service = MacParakeetService()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        let exited = expectation(description: "Cancelled process exits")
        process.terminationHandler = { _ in exited.fulfill() }
        let entered = DispatchSemaphore(value: 0)
        let proceed = DispatchSemaphore(value: 0)
        defer {
            proceed.signal()
            if process.isRunning { process.terminate() }
        }
        let startup = Task.detached {
            try service.startProcess(process) {
                entered.signal()
                guard proceed.wait(timeout: .now() + 3) == .success else { throw MacParakeetError.failed("Test startup timed out") }
                try process.run()
            }
        }
        XCTAssertEqual(entered.wait(timeout: .now() + 2), .success)
        let cancelled = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            service.cancel()
            cancelled.signal()
        }
        XCTAssertEqual(cancelled.wait(timeout: .now() + 0.1), .timedOut)
        proceed.signal()
        try await startup.value
        XCTAssertEqual(cancelled.wait(timeout: .now() + 2), .success)
        await fulfillment(of: [exited], timeout: 2)
        XCTAssertFalse(process.isRunning)
    }

    func testCancelAfterProcessFinishedReturnsImmediately() throws {
        let service = MacParakeetService()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try service.startProcess(process, run: process.run)
        process.waitUntilExit()
        let returned = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            service.cancel()
            returned.signal()
        }
        XCTAssertEqual(returned.wait(timeout: .now() + 1), .success)
        XCTAssertFalse(process.isRunning)
    }

    func testAwkwardPathsReachTheProcessAsSingleArguments() throws {
        let paths = ["/tmp/my file.mp3", "/tmp/say \"hi\".mp3", "/tmp/it's here.mp3", "/tmp/café ñ 日本語.mp3"]
        let outputDirectory = URL(fileURLWithPath: "/tmp/out dir \"q\" it's ü")
        for performance in [PerformanceMode.fullSpeed, .efficiency] {
            let command = MacParakeetCommand.make(
                cliURL: cli,
                files: paths.map { URL(fileURLWithPath: $0) },
                outputDirectory: outputDirectory,
                model: .v3,
                performance: performance
            )
            for path in paths + [outputDirectory.path] {
                XCTAssertEqual(command.arguments.filter { $0 == path }.count, 1, path)
            }
        }

        // Run them through a real process: printf prints each argument on its own line.
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/printf")
        process.arguments = ["%s\n"] + paths + [outputDirectory.path]
        process.standardOutput = pipe
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(String(decoding: data, as: UTF8.self), (paths + [outputDirectory.path]).joined(separator: "\n") + "\n")
    }

    func testMissingExecutableFailsCleanlyWithoutHanging() throws {
        XCTAssertEqual(MacParakeetError.notInstalled.errorDescription,
                       "MacParakeet is not installed. Install it, then try again.")

        let service = MacParakeetService()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/nonexistent/macparakeet-cli")
        XCTAssertThrowsError(try service.startProcess(process, run: process.run))
        let returned = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            service.cancel()
            returned.signal()
        }
        XCTAssertEqual(returned.wait(timeout: .now() + 1), .success)
        XCTAssertFalse(process.isRunning)
    }

    func testRepeatedBaseNamesKeepDistinctOutputsInOrder() {
        let output = """
          → /tmp/transcripts/a file.srt
          → /tmp/transcripts/a file-2.srt
          → /tmp/transcripts/a file-3.srt
        """
        let urls = MacParakeetService.transcriptURLs(in: output, outputDirectory: self.output)
        XCTAssertEqual(urls, ["a file.srt", "a file-2.srt", "a file-3.srt"].map {
            self.output.appendingPathComponent($0)
        })
        XCTAssertEqual(Set(urls).count, 3)
    }

    func testCancellingMidBatchKeepsFinishedOutputAndLeavesNoProcess() async throws {
        // The app runs one CLI process for the whole batch, so a stand-in script writes the
        // "first" output, then idles where the remaining files would be processed.
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = directory.appendingPathComponent("first.srt")
        let second = directory.appendingPathComponent("second.srt")

        let service = MacParakeetService()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "echo done > \"$1\"; exec sleep 30", "sh", first.path]
        let exited = expectation(description: "Cancelled batch exits")
        process.terminationHandler = { _ in exited.fulfill() }
        try service.startProcess(process, run: process.run)
        defer { if process.isRunning { process.terminate() } }

        let deadline = Date().addingTimeInterval(3)
        while !FileManager.default.fileExists(atPath: first.path), Date() < deadline {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))

        service.cancel()
        await fulfillment(of: [exited], timeout: 3)
        XCTAssertFalse(process.isRunning)
        XCTAssertTrue(FileManager.default.fileExists(atPath: first.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: second.path))
    }

    @MainActor
    func testFinderServiceQueuesClipboardFiles() throws {
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        pasteboard.writeObjects([input as NSURL, input as NSURL])
        let store = TranscriptionStore()
        let service = FinderServices(store: store)
        var error: NSString?
        service.transcribeFiles(pasteboard, userData: nil, error: &error)
        XCTAssertNil(error)
        XCTAssertEqual(store.files, [input])
        pasteboard.clearContents()
        service.transcribeFiles(pasteboard, userData: nil, error: &error)
        XCTAssertNotNil(error)
    }

}

private func waitForSignal(_ semaphore: DispatchSemaphore, seconds: Double) -> DispatchTimeoutResult {
    semaphore.wait(timeout: .now() + seconds)
}
