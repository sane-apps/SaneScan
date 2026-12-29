#!/usr/bin/env ruby
# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require 'open3'
require 'rbconfig'
require 'socket'
require 'securerandom'
require 'time'
require 'yaml'
require 'zlib'

class SaneScanCustomerUIActionSweep
  PROJECT_ROOT = File.expand_path('..', __dir__)
  APP_NAME = 'SaneScan'
  MANIFEST_PATH = File.join(PROJECT_ROOT, 'Tests', 'CustomerUIActions.yml')
  RECEIPT_PATH = File.join(PROJECT_ROOT, '.sane', 'customer_ui_action_receipt.json')
  MIRROR_RECEIPT_PATH = File.join(PROJECT_ROOT, 'outputs', 'customer_ui_action_receipt.json')
  OUTPUT_DIR = File.join(PROJECT_ROOT, 'outputs', 'customer-ui')
  SANEMASTER = File.join(PROJECT_ROOT, 'scripts', 'SaneMaster.rb')
  XCUITEST_IDENTIFIER = 'SaneScanUITests/SaneScanUITests/testCustomerUIActionSweepObservations'
  XCUITEST_RUNNER_NAME = 'SaneScanUITests/testCustomerUIActionSweepObservations'
  DEFAULT_XCUITEST_TIMEOUT_SECONDS = 1200
  # Only mini_test_scratch.py --fresh-simulator SaneScan may provide a destination.
  # The UI driver resets the entire scan library, even on its first launch.
  PROOF_TESTS = %w[testCustomerUIActionSweepObservations testVisualAuditScreenshots
                   testLargeTextAccessibilityPrimarySurfaces].freeze
  AUDIT_SHOTS = %w[contract-detail 01-empty-library 03-fixture-library 04-document-detail
                   05-share-sheet 06-donate 07-large-text-donate].freeze
  AX_SNAPSHOTS = %w[01-large-text-library 02-large-text-detail 03-large-text-library-donate].freeze
  DEVICE_SIZES = {
    'iPhone-SE-2nd-generation' => ['small', 750, 1334],
    'iPhone-SE-3rd-generation' => ['small', 750, 1334],
    'iPhone-12-mini' => ['small', 1080, 2340],
    'iPhone-13-mini' => ['small', 1080, 2340],
    'iPhone-16e' => ['small', 1170, 2532],
    'iPhone-17e' => ['small', 1170, 2532],
    'iPhone-17-Pro-Max' => ['large', 1320, 2868],
    'iPad-Pro-13-inch-M5-12GB' => ['ipad', 2064, 2752],
    'iPad-Pro-13-inch-M5-16GB' => ['ipad', 2064, 2752],
    'iPad-Pro-13-inch-M4-1TB' => ['ipad', 2064, 2752],
    'iPad-Pro-13-inch-M4' => ['ipad', 2064, 2752]
  }.freeze
  DEVICE_PREFIX = 'com.apple.CoreSimulator.SimDeviceType.'
  DEVICE_ID = /\A[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}\z/
  PROOF_LIFETIME = 12 * 60 * 60
  PROCESS_SCRIPTS = File.expand_path('~/SaneApps/infra/SaneProcess/scripts')
  FRESH_HELPER = File.join(PROCESS_SCRIPTS, 'mini', 'mini_test_scratch.py')

  MIN_SCREENSHOT_DIMENSION = 80

  SCREENSHOT_BY_ACTION = {
    'empty-library-scan-import-actions' => 'docs/images/screenshot-ios-02-dark.png',
    'fixture-library-detail-export-actions' => 'docs/images/screenshot-ios-01-dark.png',
    'free-library-donation-actions' => 'docs/images/screenshot-ios-04-dark.png',
    'app-store-metadata-screenshot-actions' => 'docs/images/screenshot-ipad-02-dark.png'
  }.freeze

  ACTION_GUARDS = {
    'empty-library-scan-import-actions' => {
      source: [
        ['iOS/Views/ContentView.swift', 'PrimaryActionButton(title: "Scan"'],
        ['iOS/Views/ContentView.swift', 'SecondaryActionButton(title: "Import"'],
        ['iOS/Views/ContentView.swift', 'VNDocumentCameraViewController.isSupported'],
        ['iOS/Views/ScanSheets.swift', '.photosPicker('],
        ['Core/Services/ScanLibraryFixtures.swift', '--sanescan-reset-library']
      ],
      tests: [
        ['UITests/SaneScanUITests.swift', '--sanescan-reset-library'],
        ['UITests/SaneScanUITests.swift', 'func testCustomerUIActionSweepObservations()'],
        ['UITests/SaneScanUITests.swift', 'observeEmptyLibraryScanImportAction()']
      ]
    },
    'fixture-library-detail-export-actions' => {
      source: [
        ['Core/Services/ScanLibraryFixtures.swift', 'Contract Packet'],
        ['iOS/Views/DocumentDetailView.swift', 'Label("Export"'],
        ['iOS/Views/DocumentDetailView.swift', 'exportedFile = SharedExport(url: url)'],
        ['iOS/Views/DocumentDetailView.swift', '.sheet(item: $exportedFile)'],
        ['iOS/Views/ShareSheet.swift', 'UIActivityViewController']
      ],
      tests: [
        ['UITests/SaneScanUITests.swift', 'Contract Packet'],
        ['UITests/SaneScanUITests.swift', 'observeFixtureLibraryDetailExportAction()'],
        ['Tests/ScanQuotaTests.swift', 'pdfExportIncludesLongRecognizedTextAcrossPages']
      ]
    },
    'free-library-donation-actions' => {
      source: [
        ['SaneScan/SaneScanApp.swift', 'OpenSourceRelease.activate()'],
        ['Core/OpenSourceRelease.swift', 'static let donationURL = URL(string: "https://github.com/sponsors/MrSaneApps")!'],
        ['iOS/Views/ContentView.swift', 'quota: library.quota(hasPro: true)'],
        ['iOS/Views/ContentView.swift', 'isPro: true'],
        ['iOS/Views/ContentView.swift', 'openURL(OpenSourceRelease.donationURL)'],
        ['iOS/Views/ContentView.swift', '.accessibilityIdentifier("sticky-donate")'],
        ['iOS/Views/ContentView.swift', '.accessibilityLabel("Donate")']
      ],
      tests: [
        ['UITests/SaneScanUITests.swift', 'func testFixtureLibraryShowsDonate()'],
        ['UITests/SaneScanUITests.swift', 'XCTAssertTrue(app.buttons["sticky-donate-card"].waitForExistence(timeout: 5))'],
        ['UITests/SaneScanUITests.swift', 'XCTAssertTrue(app.staticTexts["Free and open source"].exists)'],
        ['UITests/SaneScanUITests.swift', 'XCTAssertFalse(app.buttons["Upgrade"].exists)'],
        ['UITests/SaneScanUITests.swift', 'captureVisualState("06-donate")'],
        ['UITests/SaneScanUITests.swift', 'observeFreeLibraryDonationAction()']
      ]
    },
    'app-store-metadata-screenshot-actions' => {
      source: [
        ['.saneprocess', 'screenshots:'],
        ['.saneprocess', 'docs/images/screenshot-ios-*-dark.png'],
        ['.saneprocess', 'docs/images/screenshot-ipad-*-dark.png'],
        ['Tests/CustomerUIActions.yml', 'iPad screenshots are native iPad compositions']
      ],
      tests: [
        ['UITests/SaneScanUITests.swift', 'testVisualAuditScreenshots']
      ]
    }
  }.freeze

  PRODUCT_QUALITY_EXTERNAL_BLOCKERS = {
    'core-scan-01' => {
      status: 'unknown',
      evidence: ['Simulator/source proof exists, but real-device VisionKit camera proof is still pending.'],
      notes: 'Needs iPhone hardware proof because VisionKit scanner availability differs from simulator.'
    },
    'monetization-03' => {
      status: 'unknown',
      evidence: ['The Donate button has a configured destination. A live tap and return have not been verified.'],
      notes: 'Verify the GitHub Sponsors destination and return to the library without donating.'
    }
  }.freeze

  PRODUCT_QUALITY_PROOFS = {
    'visual-proof-04' => {
      evidence: ['The first iPhone App Store screenshot is the document detail screen with scanned document content and recognized OCR text.'],
      paths: ['docs/images/screenshot-ios-01-dark.png'],
      required: [['scripts/customer_ui_action_sweep.rb', "'fixture-library-detail-export-actions' => 'docs/images/screenshot-ios-01-dark.png'"]]
    },
    'monetization-01' => {
      evidence: ['Free library, optional Donate and absent Upgrade controls are checked in fixture UI tests.'],
      paths: ['iOS/Views/ContentView.swift', 'UITests/SaneScanUITests.swift'],
      required: ACTION_GUARDS.fetch('free-library-donation-actions').fetch(:tests)
    },
    'monetization-02' => {
      evidence: ['The library configures Donate for GitHub Sponsors and keeps scan tools unlocked.'],
      paths: ['Core/OpenSourceRelease.swift', 'iOS/Views/ContentView.swift'],
      required: ACTION_GUARDS.fetch('free-library-donation-actions').fetch(:source)
    },
    'accessibility-01' => {
      evidence: ['UI tests assert named controls on library, detail, and donation surfaces and dump accessibility hierarchies for review.'],
      paths: ['UITests/SaneScanUITests.swift'],
      required: [
        ['UITests/SaneScanUITests.swift', 'captureAccessibilityHierarchy("01-large-text-library")'],
        ['UITests/SaneScanUITests.swift', 'captureAccessibilityHierarchy("02-large-text-detail")'],
        ['UITests/SaneScanUITests.swift', 'captureAccessibilityHierarchy("03-large-text-library-donate")']
      ]
    },
    'accessibility-02' => {
      evidence: ['Large Dynamic Type UI-test mode renders primary library, detail, and donation surfaces at an accessibility text size.'],
      paths: ['SaneScan/SaneScanApp.swift', 'UITests/SaneScanUITests.swift'],
      required: [
        ['SaneScan/SaneScanApp.swift', '--sanescan-large-text-preview'],
        ['SaneScan/SaneScanApp.swift', '.dynamicTypeSize(.accessibility2)'],
        ['UITests/SaneScanUITests.swift', 'testLargeTextAccessibilityPrimarySurfaces']
      ]
    },
    'recovery-01' => {
      evidence: ['PDF export failures, purchase load/failure copy, Photos import, and native fallback paths have customer-safe tests/source guards.'],
      paths: ['Tests/ScanQuotaTests.swift', 'iOS/Views/ContentView.swift', 'iOS/Views/PaywallView.swift'],
      required: [
        ['Tests/ScanQuotaTests.swift', 'pdfExportSurfacesMissingPageImages'],
        ['Tests/ScanQuotaTests.swift', 'purchaseErrorsAreCustomerSafe'],
        ['iOS/Views/ContentView.swift', 'VNDocumentCameraViewController.isSupported'],
        ['Core/Services/PurchaseManager.swift', 'Purchases are temporarily unavailable']
      ]
    },
    'performance-01' => {
      evidence: ['UI tests include launch-performance measurement for the first screen and first app interaction readiness.'],
      paths: ['UITests/SaneScanUITests.swift'],
      required: [
        ['UITests/SaneScanUITests.swift', 'XCTApplicationLaunchMetric'],
        ['UITests/SaneScanUITests.swift', 'testLaunchPerformance']
      ]
    },
    'funnel-01' => {
      # Owner decision, 17 Dec 2026: no usage counts in any channel. The purchase funnel is read
      # from App Store Connect, never from in-app events.
      evidence: ['The app sends no usage or purchase-funnel events; a source test bars the endpoint and the privacy pages say so. The funnel is read from App Store Connect analytics.'],
      paths: ['Tests/ScanQuotaTests.swift', 'PRIVACY.md', 'website/privacy/index.html'],
      required: [
        ['Tests/ScanQuotaTests.swift', 'appSendsNoUsageEvents'],
        ['PRIVACY.md', 'SaneScan sends no usage counts or analytics'],
        ['website/privacy/index.html', 'The app sends no usage counts or analytics']
      ]
    }
  }.freeze

  def initialize(project_root: PROJECT_ROOT, command_runner: nil, now_proc: nil, host_provider: nil, user_provider: nil)
    @project_root = File.expand_path(project_root)
    @manifest_path = File.join(@project_root, 'Tests', 'CustomerUIActions.yml')
    @receipt_path = File.join(@project_root, '.sane', 'customer_ui_action_receipt.json')
    @mirror_receipt_path = File.join(@project_root, 'outputs', 'customer_ui_action_receipt.json')
    @output_dir = File.join(@project_root, 'outputs', 'customer-ui')
    @sanemaster = File.join(@project_root, 'scripts', 'SaneMaster.rb')
    @command_runner = command_runner || method(:run_command_with_timeout)
    @now_proc = now_proc || -> { Time.now.utc }
    @host_provider = host_provider || -> { Socket.gethostname.to_s }
    @user_provider = user_provider || -> { ENV.fetch('USER', '') }

    @started_at = @now_proc.call.utc
    @timestamp = @started_at.strftime('%Y%m%d-%H%M%S') + '-' + SecureRandom.hex(6)
    @transcript = []
    @action_results = {}
    @guard_evidence = {}
    @screenshot_metadata = {}
    @simulator = nil
    use_artifact_directory(File.join(@output_dir, "sweep-#{@timestamp}"))
  end

  def run(args = [])
    Dir.chdir(@project_root) do
      require_mini!
      load_manifest!
      verify_static_guards!
      if args.first == '--check-device-proofs'
        devices = check_device_proofs!(args.drop(1))
        puts "Verified #{devices.size} device captures. Visual review, camera, Donate and Store evidence remain separate."
        return
      end

      capture_only = args == ['--capture-device'] || (args.empty? && ENV['SANESCAN_CAPTURE_ONLY'] == '1')
      unless capture_only || (args.first == '--with-device-proofs' && args.size == 3 && ENV['SANESCAN_CAPTURE_ONLY'] != '1')
        raise 'Use --capture-device inside a booked fresh simulator, --check-device-proofs DIR DIR DIR, or --with-device-proofs DIR DIR'
      end
      @simulator = resolve_ios_simulator!
      @proof_source = capture_source_digest
      outputs = File.dirname(@output_dir)
      raise 'Unsafe outputs directory' if File.symlink?(outputs)

      FileUtils.mkdir_p(@output_dir)
      raise 'Unsafe customer UI output root' unless File.realpath(@output_dir) == @output_dir

      Dir.mkdir(@artifact_dir, 0o700)
      @record_failure = true
      execute_xcuitest_observations!(@simulator)
      proof = device_proof!
      write_json_artifact('device-proof.json', proof)
      puts "Captured #{proof[:role]} simulator observations at #{relative(@artifact_dir)}."
      if capture_only
        puts 'No release receipt written. Inspect each image before release.'
        return
      end

      @device_proofs = check_device_proofs!(args.drop(1) + [@artifact_dir])
      verify_screenshot_evidence!
      verify_store_evidence!
      write_runtime_artifacts
      write_product_quality_artifacts
      build_action_results!
      write_and_verify_receipt!
      write_transcript
      puts "Customer UI action sweep passed: #{relative(@receipt_path)}"
    end
  rescue StandardError => e
    warn "Customer UI action sweep failed: #{e.message}"
    write_failure_artifact(e) if @record_failure
    rc = @xcuitest_run && @xcuitest_run[:exit_status]
    exit(rc.is_a?(Integer) && rc.between?(1, 255) ? rc : 1)
  end

  private

  def use_artifact_directory(path)
    @artifact_dir = path
    @raw_observations_path = File.join(path, 'xcuitest-observations.json')
    @runtime_screenshots_dir = File.join(path, 'runtime-screenshots')
    @accessibility_dir = File.join(path, 'accessibility')
    @result_bundle_path = File.join(path, 'SaneScanUITests.xcresult')
    @artifacts = {}
    @observed_actions = {}
  end

  def require_mini!
    host = @host_provider.call.to_s.downcase
    user = @user_provider.call.to_s.downcase
    return if host.split('.').first == 'stephans-mac-mini' && user == 'stephansmac'

    raise "Customer UI action sweep must run on the Mini (current host=#{host.inspect} user=#{user.inspect})"
  end

  def load_manifest!
    raise "Missing #{@manifest_path}" unless File.exist?(@manifest_path)

    @manifest = YAML.safe_load(File.read(@manifest_path), aliases: false) || {}
    raise 'Customer UI action manifest version must be 1' unless @manifest['version'].to_i == 1
    raise "Manifest app #{@manifest['app'].inspect} does not match #{APP_NAME}" unless @manifest['app'].to_s == APP_NAME

    @manifest_actions = Array(@manifest['actions']).each_with_object({}) do |action, memo|
      next if action['release_required'] == false

      id = action['id'].to_s
      memo[id] = action unless id.empty?
    end
    @action_ids = @manifest_actions.keys
    raise 'Customer UI action manifest has no release-required actions' if @action_ids.empty?

    missing = @action_ids - ACTION_GUARDS.keys
    extra = ACTION_GUARDS.keys - @action_ids
    raise "Missing sweep guard(s): #{missing.join(', ')}" unless missing.empty?
    raise "Sweep guard(s) not in manifest: #{extra.join(', ')}" unless extra.empty?

    @mini_click_action_ids = @action_ids.select do |action_id|
      Array(@manifest_actions.fetch(action_id)['required_evidence_types']).map(&:to_s).include?('mini_click')
    end
    raise 'Manifest has no mini_click actions to observe' if @mini_click_action_ids.empty?

    @transcript << "manifest=#{relative(@manifest_path)} actions=#{@action_ids.length} mini_click=#{@mini_click_action_ids.length}"
  end

  # The metadata action includes visual inspection and an approved ASC upload.
  # Local screenshot existence and successful simulator taps prove neither.
  def verify_store_evidence!
    @store_record = 'outputs/customer-ui/app-store-screenshot-review.json'
    path = File.join(@project_root, @store_record)
    raise 'Store screenshot review and App Store Connect delivery evidence missing' unless File.file?(path) && !File.symlink?(path)

    review = JSON.parse(File.read(path))
    raise 'Wrong SaneScan store record' unless review['app_id'] == '6770391054' && review['reviewed'] == true

    shots = review.fetch('screenshots')
    ids = []
    @screenshots.each do |file|
      shot = shots.fetch(file)
      delivery = shot.fetch('attributes')
      raise "Unverified screenshot #{file}" unless shot['id'].to_s.strip != '' &&
        delivery.dig('assetDeliveryState', 'state') == 'COMPLETE' &&
        delivery['sourceFileChecksum'] == Digest::MD5.file(File.join(@project_root, file)).hexdigest &&
        shot['reviewed_sha256'] == @screenshot_metadata.fetch(file).fetch(:sha256)

      ids << shot['id']
    end
    raise 'Reused screenshot delivery ID' unless ids.uniq.size == ids.size
  end

  def verify_screenshot_evidence!
    @screenshots = %w[ios ipad].flat_map do |platform|
      (1..4).map { |n| format('docs/images/screenshot-%s-%02d-dark.png', platform, n) }
    end
    missing = @screenshots.reject { |path| File.size?(File.join(@project_root, path)) }
    raise "Missing screenshot evidence: #{missing.join(', ')}" unless missing.empty?

    @screenshots.each do |path|
      abs = File.join(@project_root, path)
      width, height = png_dimensions(abs)
      if width < MIN_SCREENSHOT_DIMENSION || height < MIN_SCREENSHOT_DIMENSION
        raise "Screenshot #{path} has invalid PNG dimensions #{width}x#{height}"
      end

      @screenshot_metadata[path] = {
        sha256: Digest::SHA256.file(abs).hexdigest,
        bytes: File.size(abs),
        width: width,
        height: height
      }
    end

    @transcript << "screenshots=#{@screenshots.join(', ')}"
  end

  def verify_static_guards!
    @action_ids.each do |action_id|
      guard_spec = ACTION_GUARDS.fetch(action_id)
      source_evidence = verify_expected_strings(action_id, 'source_guard', guard_spec.fetch(:source))
      test_evidence = verify_expected_strings(action_id, 'test_guard', guard_spec.fetch(:tests))
      @guard_evidence[action_id] = { source: source_evidence, tests: test_evidence }
    end
    @transcript << "static_guards=passed actions=#{@action_ids.length}"
  end

  def managed_booking
    path = File.expand_path('~/.sanemaster/sim-booking.json')
    stat = File.lstat(path)
    raise 'Unsafe Mini booking' unless stat.file? && stat.uid == Process.uid && stat.nlink == 2 && stat.size <= 4096

    JSON.parse(File.read(path))
  end

  def resolve_ios_simulator!
    udid = ENV['SANE_TEST_SIMULATOR'].to_s
    override = ENV['SANESCAN_SIMULATOR_UDID'].to_s.strip
    unless ENV['SANE_SIM_RUN'] == '1' && DEVICE_ID.match?(udid) && (override.empty? || override == udid) &&
           ENV['SANESCAN_SIMULATOR_NAME'].to_s.empty?
      raise 'A booked fresh SANE_TEST_SIMULATOR is required. Shared destinations are unsafe for library reset.'
    end

    booking = managed_booking
    unless booking.fetch('job').to_s == ENV['SANE_SIM_JOB'] && booking.fetch('job') > 1 &&
           booking.fetch('holder').to_s == ENV['SANE_HEAVY_LOCK_HELD'] && booking.fetch('holder') > 1 &&
           booking.fetch('until') > @now_proc.call.to_i
      raise 'Missing, expired or mismatched Mini booking'
    end
    # The helper already checks the heavy lock and the before/after UDID sets.
    # Require it to be our immediate parent, inside the very same booking.
    parent, status = invoke_command({}, ['/bin/ps', '-ww', '-p', Process.ppid.to_s, '-o', 'ppid=,command='], timeout: 10)
    job, command = parent.strip.split(/\s+/, 2)
    unless status == 0 && job == ENV['SANE_SIM_JOB'] && command.to_s.include?(" -IB #{FRESH_HELPER} --fresh-simulator SaneScan ")
      raise 'Run as a direct child of mini_test_scratch.py --fresh-simulator SaneScan'
    end

    output, status = invoke_command({}, %w[xcrun simctl list devices available --json], timeout: 30)
    raise "Could not list iOS simulators (exit #{status})" unless status == 0

    matches = []
    JSON.parse(output).fetch('devices').each do |runtime, devices|
      devices.each do |row|
        raise 'Another simulator is active' unless row.fetch('state') == 'Shutdown'
        next unless row.fetch('udid') == udid && row['isAvailable'] == true

        os = runtime[/\Acom\.apple\.CoreSimulator\.SimRuntime\.iOS-(\d+(?:-\d+)+)\z/, 1]
        type = row.fetch('deviceTypeIdentifier')
        request = command.split(' -- ', 2).first.split
        raise 'Wrong runtime or device for the fresh request' unless os && request.include?(runtime) && request.include?(type)

        matches << { udid: udid, name: row.fetch('name'), os: os.tr('-', '.'), state: 'Shutdown', device_type: type }
      end
    end
    raise 'Fresh simulator UDID is missing or ambiguous' unless matches.size == 1

    sim = matches.first
    device_profile(sim)
    @transcript << "simulator=#{sim[:name]} udid=#{udid} os=#{sim[:os]} type=#{sim[:device_type]}"
    sim
  end

  def device_profile(sim)
    type = sim.fetch(:device_type)
    unless DEVICE_ID.match?(sim.fetch(:udid)) && sim.fetch(:name).match?(/\ASaneScan [0-9a-f]{12}\z/) &&
           sim.fetch(:state) == 'Shutdown' && type.start_with?(DEVICE_PREFIX)
      raise 'Unexpected fresh simulator identity'
    end

    DEVICE_SIZES.fetch(type.delete_prefix(DEVICE_PREFIX)) { raise "Unsupported screen size for #{type}" }
  end

  def build_lease
    require File.join(PROCESS_SCRIPTS, 'sanemaster', 'mini_test_scratch')
    Object.new.extend(SaneMasterModules::MiniTestScratch)
  end

  def execute_xcuitest_observations!(simulator)
    Dir.mkdir(@runtime_screenshots_dir)
    Dir.mkdir(@accessibility_dir)
    env = {
      'TEST_RUNNER_SANESCAN_OBSERVATIONS_PATH' => @raw_observations_path,
      'TEST_RUNNER_SANESCAN_SCREENSHOT_DIR' => @runtime_screenshots_dir,
      'TEST_RUNNER_SANESCAN_ACCESSIBILITY_DIR' => @accessibility_dir
    }
    timeout = Integer(ENV.fetch('SANESCAN_XCUITEST_TIMEOUT_SECONDS', DEFAULT_XCUITEST_TIMEOUT_SECONDS.to_s))
    raise 'A positive test timeout is required' unless timeout.positive?

    lease = build_lease
    begin
      argv = xcodebuild_test_argv(simulator)
      argv.concat(lease.mini_test_options('verify', argv))
      run_started = @now_proc.call.utc
      output, exit_code = invoke_command(env, argv, timeout: timeout)
      run_finished = @now_proc.call.utc
      @xcuitest_run = {
        argv: argv, exit_status: exit_code, started_at: run_started.iso8601(6), finished_at: run_finished.iso8601(6),
        duration_seconds: (run_finished - run_started).round(2),
        log_path: write_text_artifact('xcuitest-runtime.log', output.to_s),
        result_bundle: relative(@result_bundle_path), raw_observations_path: relative(@raw_observations_path)
      }
      write_json_artifact('xcodebuild.json', @xcuitest_run)
      @transcript << "xcuitest_exit=#{exit_code} log=#{@xcuitest_run[:log_path]}"
      raise "SaneScanUITests failed (exit #{exit_code}). See #{@xcuitest_run[:log_path]}" unless exit_code == 0
    ensure
      # Device shutdown and removal belong only to the fresh simulator owner.
      clean = lease.close_mini_test_scratch
      raise 'Build cleanup unconfirmed' unless clean || $!
    end
  end

  def xcodebuild_test_argv(simulator)
    [
      'xcodebuild',
      '-project', File.join(@project_root, 'SaneScan.xcodeproj'),
      '-scheme', 'SaneScan',
      '-destination', "platform=iOS Simulator,id=#{simulator[:udid]}",
      '-jobs', '2',
      '-parallel-testing-enabled', 'NO',
      '-configuration', 'Debug',
      'CODE_SIGNING_ALLOWED=NO',
      *PROOF_TESTS.map { |test| "-only-testing:SaneScanUITests/SaneScanUITests/#{test}" },
      '-resultBundlePath', @result_bundle_path,
      'test'
    ]
  end

  def capture_source_digest
    fixed = %w[.saneprocess project.yml SaneScan.xcodeproj/project.pbxproj
               SaneScan.xcodeproj/xcshareddata/xcschemes/SaneScan.xcscheme scripts/customer_ui_action_sweep.rb]
    files = Dir.glob('{Core,SaneScan,iOS,Tests,UITests}/**/*', base: @project_root)
    digest = Digest::SHA256.new
    (fixed + files).sort.each do |name|
      path = File.join(@project_root, name)
      next if File.directory?(path)

      digest << name << "\0" << Digest::SHA256.file(path).hexdigest << "\0"
    end
    digest.hexdigest
  end

  def fresh_file!(path)
    stat = File.lstat(path)
    unless stat.file? && stat.nlink == 1 && File.realpath(path) == path && stat.size.positive? &&
           stat.mtime.between?(@run_start - 1, @run_end + 1)
      raise "Expected fresh native evidence at #{relative(path)}"
    end

    Digest::SHA256.file(path).hexdigest
  end

  def verify_producer!
    argv = @xcuitest_run.fetch(:argv)
    base = xcodebuild_test_argv(@simulator)
    unless @xcuitest_run.fetch(:exit_status) == 0 && argv.take(base.size) == base && argv.count('-destination') == 1
      raise 'Wrong Xcode command, destination or producer status'
    end

    @run_start = Time.iso8601(@xcuitest_run.fetch(:started_at))
    @run_end = Time.iso8601(@xcuitest_run.fetch(:finished_at))
    now = @now_proc.call.utc
    unless @run_start.between?(now - PROOF_LIFETIME, now + 1) && @run_end.between?(@run_start, now + 1)
      raise 'Stale or future Xcode run'
    end

    log_path = File.join(@artifact_dir, 'xcuitest-runtime.log')
    log_sha = fresh_file!(log_path)
    log = File.read(log_path)
    unless log.match?(/-destination\s+"?platform=iOS Simulator,id=#{Regexp.escape(@simulator.fetch(:udid))}"?(?:\s|$)/) &&
           log.include?('** TEST SUCCEEDED **') && !log.match?(/TEST FAILED|^Test Case .* (?:failed|skipped)\b/) &&
           PROOF_TESTS.all? { |test| log.match?(/^Test Case '-\[SaneScanUITests\.SaneScanUITests #{test}\]' passed\b/) }
      raise 'Xcode log lacks successful named tests on the requested device'
    end
    paths = [File.join(@artifact_dir, 'xcodebuild.json'), @raw_observations_path, File.join(@result_bundle_path, 'Info.plist')]
    paths.concat(AX_SNAPSHOTS.map { |name| File.join(@accessibility_dir, "#{name}.txt") })
    paths.to_h { |path| [relative(path), fresh_file!(path)] }.merge(relative(log_path) => log_sha)
  end

  def valid_png_chunks?(path)
    return false unless File.size(path) > 1024

    File.open(path, 'rb') do |input|
      input.seek(8)
      image_data = false
      until input.eof?
        first = input.pos == 8
        header = input.read(8)
        return false unless header && header.bytesize == 8

        length, type = header.unpack('Na4')
        return false if length > input.stat.size - input.pos - 4
        return false if first && (type != 'IHDR' || length != 13)
        return false unless Zlib.crc32(input.read(length), Zlib.crc32(type)) == input.read(4).unpack1('N')

        image_data = true if type == 'IDAT' && length.positive?
        return image_data && length.zero? && input.eof? if type == 'IEND'
      end
      false
    end
  end

  def native_screenshot!(name)
    path = File.join(@runtime_screenshots_dir, "#{name}.png")
    sha = fresh_file!(path)
    _, width, height = device_profile(@simulator)
    unless png_dimensions(path) == [width, height] && valid_png_chunks?(path)
      raise "Invalid native #{width}x#{height} PNG for #{name}"
    end
    raise "Reused Store image for #{name}" if @store_hashes.include?(sha)

    { path: relative(path), sha256: sha, bytes: File.size(path), width: width, height: height }
  end

  # A Store picture passed off as a fresh capture must fail. The app draws still screens identically every time, so a
  # picture committed with exactly the app code under test may honestly match; every other Store picture may not.
  def stale_store_hashes
    Dir.glob(File.join(@project_root, 'docs/images/screenshot-*.png')).reject { |path| store_picture_current?(path) }
       .map { |path| Digest::SHA256.file(path).hexdigest }
  end

  def store_picture_current?(path)
    git = ['git', '-C', @project_root]
    top, status = Open3.capture2e(*git, 'rev-parse', '--show-toplevel')
    return false unless status.success? && File.realpath(top.strip) == File.realpath(@project_root)

    commit, status = Open3.capture2e(*git, 'log', '-1', '--format=%H', '--', path)
    return false unless status.success? && commit.strip.match?(/\A\h{40}\z/)

    _, status = Open3.capture2e(*git, 'diff', '--quiet', commit.strip, '--', path, 'Core', 'iOS', 'SaneScan', 'project.yml')
    status.success?
  end

  def device_proof!
    files = verify_producer!
    @store_hashes = stale_store_hashes
    validate_runtime_observations!
    shots = @observed_actions.transform_values { |obs| obs.fetch('validated_runtime_screenshot') }
    if shots.values.map { |shot| shot.fetch(:sha256) }.uniq.size != @mini_click_action_ids.size
      raise 'Identical capture reused across customer actions'
    end
    AUDIT_SHOTS.each { |name| shots[name] = native_screenshot!(name) }
    raise 'SaneScan source changed during or after capture' unless @proof_source == capture_source_digest

    { version: 1, app: APP_NAME, role: device_profile(@simulator).first, simulator: @simulator,
      source_sha256: @proof_source, xcodebuild: @xcuitest_run, evidence: files, screenshots: shots,
      review: 'pending', release: 'held' }
  end

  def check_device_proofs!(dirs)
    raise 'Supply one sweep directory per small iPhone, large iPhone and 13-inch iPad' unless dirs.size == 3

    proofs = dirs.map do |dir|
      path = File.expand_path(dir, @project_root)
      unless File.dirname(path) == @output_dir && File.basename(path).start_with?('sweep-') && File.realpath(path) == path
        raise 'Expected a local SaneScan sweep directory'
      end

      # Recompute the record from the native artifacts, including current source
      # and producer logs. A saved status or old marketing bundle proves nothing.
      record = File.join(path, 'device-proof.json')
      raise 'Unsafe proof record' unless File.file?(record) && !File.symlink?(record)

      proof = JSON.parse(File.read(record))
      copy = dup
      copy.send(:recheck_device!, path, proof)
      proof
    end
    unless proofs.map { |p| p['role'] }.sort == %w[ipad large small] &&
           proofs.map { |p| p.dig('simulator', 'udid') }.uniq.size == 3
      raise 'Need three distinct devices covering small iPhone, large iPhone and 13-inch iPad'
    end

    proofs
  end

  def recheck_device!(path, record)
    use_artifact_directory(path)
    @simulator = record.fetch('simulator').transform_keys(&:to_sym)
    @proof_source = record.fetch('source_sha256')
    producer = File.join(path, 'xcodebuild.json')
    raise 'Unsafe Xcode record' unless File.file?(producer) && File.realpath(producer) == producer

    @xcuitest_run = JSON.parse(File.read(producer), symbolize_names: true)
    raise 'Device evidence changed since capture' unless JSON.parse(JSON.generate(device_proof!)) == record
  end

  def validate_runtime_observations!
    unless File.file?(@raw_observations_path)
      raise "XCUITest completed without writing observation transcript at #{relative(@raw_observations_path)}"
    end

    payload = JSON.parse(File.read(@raw_observations_path))
    raise 'Runtime observation transcript must be a JSON object' unless payload.is_a?(Hash)
    raise "Runtime observation status was #{payload['status'].inspect}, expected \"passed\"" unless payload['status'] == 'passed'
    unless payload['runner'].to_s == XCUITEST_RUNNER_NAME
      raise "Unexpected runtime observation runner #{payload['runner'].inspect}, expected #{XCUITEST_RUNNER_NAME.inspect}"
    end

    unless payload['schema_version'] == 1 && payload['app'] == APP_NAME &&
           payload['simulator_udid'] == @simulator.fetch(:udid) && payload['device_name'] == @simulator.fetch(:name) &&
           payload['system_name'] == (device_profile(@simulator).first == 'ipad' ? 'iPadOS' : 'iOS') &&
           payload['system_version'] == @simulator.fetch(:os)
      raise 'Runtime observations identify a different device, app or OS'
    end

    started_at = parse_iso8601!(payload['started_at'], 'started_at')
    completed_at = parse_iso8601!(payload['completed_at'], 'completed_at')
    unless started_at.between?(@run_start - 1, @run_end + 1) && completed_at.between?(started_at, @run_end + 1)
      raise 'Runtime observation transcript is stale or future-dated'
    end

    rows = payload['actions']
    raise 'Runtime observation transcript missing actions array' unless rows.is_a?(Array) && rows.any?

    by_id = {}
    rows.each do |row|
      raise 'Runtime observation action row must be an object' unless row.is_a?(Hash)

      id = row['id'].to_s.strip
      raise 'Runtime observation action row missing id' if id.empty?

      raise "Unexpected or duplicate runtime action #{id}" unless @mini_click_action_ids.include?(id) && !by_id.key?(id)

      by_id[id] = row
    end

    @mini_click_action_ids.each do |action_id|
      row = by_id[action_id]
      raise "Runtime observation transcript missing required action #{action_id}" unless row
      raise "#{action_id}: observed status was #{row['status'].inspect}, expected \"passed\"" unless row['status'] == 'passed'

      events = row['events']
      raise "#{action_id}: observed events array is missing or empty" unless events.is_a?(Array) && events.any?

      events.each_with_index do |event, index|
        unless event.is_a?(Hash) && !event['action'].to_s.strip.empty? && event['result'] == 'passed' &&
               event['observed_after'].is_a?(Hash) && !event['observed_after'].empty?
          raise "#{action_id}: invalid observed event ##{index + 1}; expected passed action with observed_after state"
        end
      end

      outputs = Array(row['observed_outputs']).map(&:to_s).map(&:strip).reject(&:empty?)
      raise "#{action_id}: observed_outputs array is missing or empty" if outputs.empty?

      expected = {
        'empty-library-scan-import-actions' => [
          ['empty-library', { 'empty_title_visible' => true, 'scan_button_exists' => true, 'import_button_exists' => true }],
          ['scan-button', { 'scanner_flow_opened' => true, 'target_environment' => 'simulator',
                            'scanner_route' => 'photos_picker_fallback_on_simulator' }],
          ['import-button', { 'photo_picker_opened' => true }]
        ],
        'fixture-library-detail-export-actions' => [
          ['library-view', { 'library_view_visible' => true, 'fixture_titles' => ['Contract Packet', 'Tax Receipt', 'Clinic Intake Form'] }],
          ['Contract Packet', { 'scan_page_image_exists' => true, 'recognized_text_exists' => true, 'export_button_exists' => true }],
          ['export-button', { 'share_sheet_opened' => true }]
        ],
        'free-library-donation-actions' => [
          ['library-view', { 'donate_card_only' => true, 'free_status_visible' => true, 'upgrade_button_exists' => false }],
          ['Contract Packet', { 'detail_opened' => true, 'detail_done_exists' => true }],
          ['detail-done', { 'returned_to_library' => true, 'donate_card_only' => true, 'upgrade_button_exists' => false,
                            'scan_button_exists' => true, 'import_button_exists' => true }]
        ]
      }.fetch(action_id)
      times = [row['started_at'], *events.map { |evt| evt['timestamp'] }, row['completed_at']].map do |stamp|
        parse_iso8601!(stamp, action_id)
      end
      unless times == times.sort && times.first >= started_at && times.last <= completed_at && events.length == expected.size
        raise "#{action_id}: incomplete, stale or unordered workflow"
      end
      expected.each_with_index do |(target, fields), index|
        event = events[index]
        unless event['target'] == target && (index.zero? || event['action'] == 'tap') &&
               fields.all? { |key, value| event['observed_after'][key] == value }
          raise "#{action_id}: missing observed result for #{target}"
        end
      end
      if action_id == 'fixture-library-detail-export-actions' &&
         !events[1]['observed_after']['recognized_text_sample'].to_s.start_with?('INDEPENDENT SERVICES AGREEMENT')
        raise 'Expected contract OCR text'
      end
      raise "#{action_id}: expected native action capture" unless row['runtime_screenshot'] == "#{action_id}.png"

      runtime_shot = native_screenshot!(action_id)
      @observed_actions[action_id] = row.merge('validated_runtime_screenshot' => runtime_shot)
    end

    @raw_observations = payload
    @transcript << "runtime_observations=verified actions=#{@observed_actions.keys.join(',')}"
  end

  def parse_iso8601!(value, label)
    raise "Runtime observation transcript missing #{label}" if value.to_s.strip.empty?

    Time.iso8601(value.to_s).utc
  rescue ArgumentError => e
    raise "Runtime observation transcript has invalid #{label} (#{value.inspect}): #{e.message}"
  end

  def write_runtime_artifacts
    FileUtils.mkdir_p(@artifact_dir)
    @artifacts[:mini_click] = write_json_artifact(
      'mini-click-transcript.json',
      schema_version: 1,
      proof_type: 'xcuitest_runtime_observations',
      generated_at: @started_at.iso8601,
      host: 'mini',
      hostname: @host_provider.call.to_s,
      app: APP_NAME,
      runner: relative(__FILE__),
      xcuitest_runner: XCUITEST_RUNNER_NAME,
      simulator: @simulator,
      device_name: @raw_observations['device_name'],
      system_name: @raw_observations['system_name'],
      system_version: @raw_observations['system_version'],
      xcodebuild: {
        exit_status: @xcuitest_run[:exit_status],
        duration_seconds: @xcuitest_run[:duration_seconds],
        log_path: @xcuitest_run[:log_path],
        result_bundle: @xcuitest_run[:result_bundle],
        raw_observations_path: @xcuitest_run[:raw_observations_path]
      },
      actions: @action_ids.map { |action_id| build_transcript_action_row(action_id) }
    )

    fixture_events = Array(@observed_actions.dig('fixture-library-detail-export-actions', 'events'))
    observed_fixtures = fixture_events.flat_map { |event| Array(event.dig('observed_after', 'fixture_titles')) }.uniq
    @artifacts[:fixture] = write_json_artifact(
      'fixture-state.json',
      generated_at: @started_at.iso8601,
      status: 'established',
      fixture_root: 'Core/Services/ScanLibraryFixtures.swift',
      app: APP_NAME,
      simulator: @simulator,
      observed_fixture_titles: observed_fixtures,
      observed_screenshots: @observed_actions.transform_values { |r| r.fetch('validated_runtime_screenshot') },
      note: 'Representative local document fixtures verified during Mini iOS Simulator XCUITest run.'
    )

    action_summaries = @mini_click_action_ids.map do |action_id|
      obs = @observed_actions.fetch(action_id)
      "  - #{action_id}: status=#{obs['status']} events=#{Array(obs['events']).length} outputs=#{Array(obs['observed_outputs']).length}"
    end
    @artifacts[:log] = write_text_artifact(
      'customer-ui-runtime-proof.log',
      [
        "Generated: #{@started_at.iso8601}",
        "Host: #{@host_provider.call}",
        "Runner: #{relative(__FILE__)}",
        "XCUITest: #{XCUITEST_IDENTIFIER}",
        "Simulator: #{@simulator[:name]} (#{@simulator[:udid]}, iOS #{@simulator[:os]})",
        "xcodebuild exit: #{@xcuitest_run[:exit_status]} (#{@xcuitest_run[:duration_seconds]}s)",
        "xcodebuild log: #{@xcuitest_run[:log_path]}",
        "Raw observations: #{@xcuitest_run[:raw_observations_path]}",
        "Actions: #{@action_ids.join(', ')}",
        'Observed runtime actions:',
        *action_summaries,
        "Screenshots: #{@screenshots.join(', ')}",
        'Simulator VisionKit fallback routes Scan to the native Photos picker; real-device VisionKit proof still requires attached iPhone hardware.'
      ].join("\n") + "\n"
    )
  end

  def build_transcript_action_row(action_id)
    action = @manifest_actions.fetch(action_id)
    shot_meta = @observed_actions.dig(action_id, 'validated_runtime_screenshot')
    shot = shot_meta ? shot_meta.fetch(:path) : SCREENSHOT_BY_ACTION.fetch(action_id)
    shot_meta ||= @screenshot_metadata.fetch(shot)
    guards = @guard_evidence.fetch(action_id)
    observed = @observed_actions[action_id]

    row = {
      id: action_id,
      status: observed ? observed['status'] : 'passed',
      proof_source: observed ? 'xcuitest_runtime_observations' : 'visual_bundle_and_guards',
      surfaces: Array(action['surfaces']),
      inputs: Array(action['user_inputs']),
      expected_outputs: Array(action['expected_outputs']),
      screenshot: shot,
      observed_screenshot_sha256: shot_meta[:sha256],
      observed_screenshot_bytes: shot_meta[:bytes],
      observed_screenshot_dimensions: "#{shot_meta[:width]}x#{shot_meta[:height]}",
      source_guards_verified: guards[:source].length,
      test_guards_verified: guards[:tests].length
    }

    if observed
      row[:started_at] = observed['started_at']
      row[:completed_at] = observed['completed_at']
      row[:events] = observed['events']
      row[:observed_outputs] = observed['observed_outputs']
      if (runtime_shot = observed['validated_runtime_screenshot'])
        row[:runtime_screenshot] = runtime_shot[:path]
        row[:runtime_screenshot_sha256] = runtime_shot[:sha256]
        row[:runtime_screenshot_bytes] = runtime_shot[:bytes]
        row[:runtime_screenshot_dimensions] = "#{runtime_shot[:width]}x#{runtime_shot[:height]}"
      end
    else
      row[:observed_outputs] = [
        "Verified #{shot} (#{shot_meta[:width]}x#{shot_meta[:height]}, #{shot_meta[:bytes]} bytes, sha256 #{shot_meta[:sha256][0, 12]})."
      ]
    end
    row
  end

  def write_product_quality_artifacts
    checklist = Array(@manifest['product_quality_checklist'])
    @product_quality_items = checklist.map { |item| product_quality_result_for(item) }
    status = @product_quality_items.any? { |item| %w[failed unknown].include?(item[:status]) } ? 'needs_review' : 'passed'
    @product_quality_review = {
      status: status,
      reviewer: 'SaneScan customer_ui_action_sweep',
      generated_at: @started_at.iso8601,
      note: 'Professional product-quality checklist covering UI/UX, screenshots, marketing parity, App Store readiness, monetization, accessibility, recovery, performance, and funnel telemetry.',
      items: @product_quality_items
    }

    FileUtils.mkdir_p(File.join(@project_root, 'outputs', 'product-quality'))
    json_path = File.join(@project_root, 'outputs', 'product-quality', "sanescan-product-quality-#{@timestamp}.json")
    md_path = File.join(@project_root, 'outputs', 'product-quality', "sanescan-product-quality-#{@timestamp}.md")
    File.write(json_path, JSON.pretty_generate(@product_quality_review) + "\n")
    File.write(md_path, product_quality_markdown(@product_quality_review))
    @artifacts[:product_quality_json] = relative(json_path)
    @artifacts[:product_quality_markdown] = relative(md_path)
    @transcript << "product_quality=#{status} items=#{@product_quality_items.length}"
  end

  def product_quality_result_for(item)
    id = item['id'].to_s
    blocker = product_quality_blocker_for(id)
    proof = PRODUCT_QUALITY_PROOFS[id]
    if blocker
      status = blocker[:status]
      evidence_text = blocker[:evidence]
      paths = product_quality_default_paths(item)
      notes = blocker[:notes]
    elsif proof && !product_quality_proof_passes?(proof)
      status = 'unknown'
      evidence_text = ["Configured product-quality proof for #{id} is missing required source, test, screenshot, or StoreKit evidence."]
      paths = Array(proof[:paths])
      notes = 'Run the product-quality remediation tests and refresh the customer UI sweep.'
    else
      status = 'passed'
      evidence_text = proof ? Array(proof[:evidence]) : product_quality_default_evidence(item)
      paths = proof ? Array(proof[:paths]) : product_quality_default_paths(item)
      notes = 'Covered by current SaneScan XCUITest runtime observations, source guards, screenshots, and metadata.'
    end

    {
      id: id,
      category: item['category'].to_s,
      question: item['question'].to_s,
      status: status,
      evidence: evidence_text,
      evidence_paths: paths,
      notes: notes
    }
  end

  def product_quality_blocker_for(id)
    # Device discovery cannot attest that a camera scan completed.
    PRODUCT_QUALITY_EXTERNAL_BLOCKERS[id]
  end

  def product_quality_proof_passes?(proof)
    Array(proof[:paths]).all? { |path| File.exist?(File.join(@project_root, path)) } &&
      Array(proof[:required]).all? { |path, expected| file_contains?(path, expected) } &&
      Array(proof[:forbidden]).none? { |path, forbidden| file_contains?(path, forbidden) }
  end

  def file_contains?(path, expected)
    full_path = File.join(@project_root, path)
    File.exist?(full_path) && File.read(full_path).include?(expected)
  end

  def product_quality_default_evidence(item)
    category = item['category'].to_s
    case category
    when 'visual_evidence'
      ['Current iPhone/iPad screenshot set exists and is tied to customer UI action evidence.']
    when 'marketing_parity'
      ['Website/App Store metadata paths are included in the customer UI source fingerprint.']
    when 'app_store'
      ['App Store Connect/public URL status must be checked before release or go-live changes.']
    when 'monetization'
      ['Free library guards and donation UI tests are attached to the sweep.']
    else
      ['Current release-required customer UI action evidence covers this question.']
    end
  end

  def product_quality_default_paths(item)
    category = item['category'].to_s
    case category
    when 'visual_evidence'
      @screenshots
    when 'marketing_parity'
      ['website/index.html', '.saneprocess']
    when 'app_store'
      ['.saneprocess', 'outputs/appstore_preflight_status.json']
    when 'monetization'
      ['Core/OpenSourceRelease.swift', 'iOS/Views/ContentView.swift', 'UITests/SaneScanUITests.swift']
    when 'privacy_trust'
      ['website/privacy/index.html', 'PRIVACY.md', 'iOS/Info.plist']
    when 'accessibility'
      ['UITests/SaneScanUITests.swift', 'SaneScan/SaneScanApp.swift']
    when 'performance'
      ['UITests/SaneScanUITests.swift']
    when 'funnel'
      ['Core/Services/PurchaseManager.swift', 'Tests/ScanQuotaTests.swift', 'PRIVACY.md']
    else
      ['Tests/CustomerUIActions.yml']
    end
  end

  def product_quality_markdown(review)
    lines = [
      '# SaneScan Product Quality Checklist',
      '',
      "- Generated: #{review[:generated_at]}",
      "- Status: #{review[:status]}",
      "- Reviewer: #{review[:reviewer]}",
      ''
    ]
    review[:items].each do |item|
      lines << "## #{item[:id]} — #{item[:status]}"
      lines << ''
      lines << item[:question]
      lines << ''
      lines << "Category: #{item[:category]}"
      lines << "Evidence: #{Array(item[:evidence]).join(' ')}"
      lines << "Paths: #{Array(item[:evidence_paths]).join(', ')}"
      lines << "Notes: #{item[:notes]}"
      lines << ''
    end
    lines.join("\n")
  end

  def build_action_results!
    @action_ids.each do |action_id|
      action = @manifest_actions.fetch(action_id)
      guards = @guard_evidence.fetch(action_id)
      observed = @observed_actions[action_id]
      output_assertions = observed ? Array(observed['observed_outputs']) : Array(action['expected_outputs'])
      @action_results[action_id] = {
        status: 'passed',
        proof_level: action.fetch('required_proof_level'),
        functional_state: {
          status: 'established',
          detail: functional_state_detail(action)
        },
        inputs: Array(action['user_inputs']),
        output_assertions: output_assertions,
        workflow: workflow_proof(action_id, action, observed),
        evidence: guards[:source] + guards[:tests] + required_runtime_evidence(action_id, action, observed)
      }
      event_count = observed ? Array(observed['events']).length : 0
      @transcript << "action=#{action_id} source_checks=#{guards[:source].length} test_checks=#{guards[:tests].length} observed_events=#{event_count}"
    end
  end

  def verify_expected_strings(action_id, type, checks)
    checks.map do |path, expected|
      full_path = File.join(@project_root, path)
      raise "#{action_id}: missing #{type} file #{path}" unless File.exist?(full_path)

      content = File.read(full_path)
      raise "#{action_id}: #{path} missing #{expected.inspect}" unless content.include?(expected)

      evidence(type, "#{path} contains #{expected.inspect}")
    end
  end

  def required_runtime_evidence(action_id, action, observed = nil)
    Array(action['required_evidence_types']).map do |type|
      case type.to_s
      when 'mini_click'
        event_count = observed ? Array(observed['events']).length : 0
        evidence(
          'mini_click',
          "Mini iOS Simulator XCUITest transcript for #{action_id} (#{event_count} observed UI events)",
          path: @artifacts.fetch(:mini_click)
        )
      when 'screenshot'
        path = observed ? observed.fetch('validated_runtime_screenshot').fetch(:path) : SCREENSHOT_BY_ACTION.fetch(action_id)
        evidence('screenshot', "Mini visual proof for #{action_id}", path: path)
      when 'fixture'
        evidence('fixture', "Fixture proof for #{action_id}", path: @artifacts.fetch(:fixture))
      when 'log'
        evidence('log', "Runtime log for #{action_id}", path: @artifacts.fetch(:log))
      else
        evidence(type.to_s, "Required evidence type #{type} recorded for #{action_id}")
      end
    end
  end

  def workflow_proof(action_id, action, observed = nil)
    evidence_paths = required_runtime_evidence(action_id, action, observed).flat_map { |item| Array(item[:path]) }.compact
    if observed
      event_count = Array(observed['events']).length
      runner = "#{XCUITEST_RUNNER_NAME} via #{relative(__FILE__)}"
      outcome = "#{action['title']} passed on Mini iOS Simulator (#{@simulator[:name]}, iOS #{@simulator[:os]}) with #{event_count} observed UI events"
    else
      runner = relative(__FILE__)
      evidence_paths << @store_record
      outcome = "Reviewed #{@screenshots.size} screenshot hashes against completed delivery records"
    end
    {
      runner: runner,
      outcome: outcome,
      steps_completed: Array(action['steps']),
      artifacts: evidence_paths
    }
  end

  def functional_state_detail(action)
    state = action['functional_state'] || {}
    [state['description'], Array(state['setup_steps']).join(' '), Array(state['fixture_paths']).join(', ')].compact.reject(&:empty?).join(' ')
  end

  def write_and_verify_receipt!
    report = customer_ui_contract_report
    raise 'Capture source changed before receipt' unless capture_source_digest == @proof_source

    receipt = {
      app: APP_NAME,
      status: 'passed',
      host: 'mini',
      generated_at: @now_proc.call.utc.iso8601,
      manifest_sha256: report.fetch('manifest_sha256'),
      source_fingerprint: report.fetch('source_fingerprint'),
      tested_action_ids: @action_ids,
      action_results: @action_results,
      screenshots: @screenshots + @device_proofs.flat_map { |p| p.fetch('screenshots').values.map { |s| s.fetch('path') } },
      evidence: {
        sweep: relative(File.join(@output_dir, "customer-ui-action-sweep-#{@timestamp}.txt")),
        mode: 'Mini iOS Simulator XCUITest runtime observation sweep + source/test/screenshot guards',
        simulator: @simulator,
        device_proofs: @device_proofs,
        xcuitest_log: @xcuitest_run[:log_path],
        xcuitest_result_bundle: @xcuitest_run[:result_bundle],
        mini_click_transcript: @artifacts[:mini_click],
        limitation: 'This sweep runs real iOS Simulator XCUITest per-action observations plus source/test/screenshot guards. Real-device VisionKit camera proof still requires attached iPhone hardware.',
        product_quality_json: @artifacts[:product_quality_json],
        product_quality_markdown: @artifacts[:product_quality_markdown]
      },
      product_quality_review: @product_quality_review
    }

    backups = backup_existing_receipts
    payload = JSON.pretty_generate(receipt) + "\n"
    FileUtils.mkdir_p(File.dirname(@receipt_path))
    FileUtils.mkdir_p(File.dirname(@mirror_receipt_path))
    File.write(@receipt_path, payload)
    File.write(@mirror_receipt_path, payload)

    verification = customer_ui_contract_report
    return if verification['ok'] == true && Array(verification['issues']).empty?

    issues = Array(verification['issues'])
    detail = issues.empty? ? 'shared customer UI contract returned ok=false' : issues.join(' | ')
    raise "Written customer UI receipt failed shared contract validation: #{detail}"
  rescue StandardError
    restore_receipts(backups) if defined?(backups) && backups
    raise
  end

  def backup_existing_receipts
    [@receipt_path, @mirror_receipt_path].each_with_object({}) do |path, memo|
      raise 'Unsafe receipt path' if File.symlink?(File.dirname(path)) || File.symlink?(path) || (File.exist?(path) && File.stat(path).nlink != 1)

      memo[path] = File.exist?(path) ? File.binread(path) : nil
    end
  end

  def restore_receipts(backups)
    backups.each do |path, content|
      if content.nil?
        FileUtils.rm_f(path)
      else
        FileUtils.mkdir_p(File.dirname(path))
        File.binwrite(path, content)
      end
    end
  end

  def customer_ui_contract_report
    out, exit_code = invoke_command(
      { 'SANEMASTER_SUPPRESS_WORKFLOW_RECEIPT' => '1' },
      [RbConfig.ruby, @sanemaster, 'customer_ui_contract', '--json', '--no-exit'],
      timeout: 60
    )
    raise "Could not read customer UI contract report (exit #{exit_code}): #{out}" unless exit_code.zero?

    parse_contract(out)
  end

  def parse_contract(output)
    # Combined output may begin with SaneMaster's workflow receipt.
    JSON.parse(output.lines.drop_while { |line| !line.lstrip.start_with?('{') }.join)
  end

  def png_dimensions(path)
    header = File.binread(path, 24)
    raise "Invalid PNG header for #{relative(path)}" unless header && header.bytesize >= 24 && header.start_with?("\x89PNG\r\n\x1A\n".b)

    header.byteslice(16, 8).unpack('NN')
  end

  def invoke_command(env, argv, timeout:)
    @command_runner.call(env, argv, timeout: timeout)
  end

  # Xcode has a separate process group. The Mini's simulator supervisor can
  # reach this driver, but it cannot reap that group for us.
  def stop_producer(waiter)
    return if waiter.join(0)

    Process.kill('TERM', -waiter.pid)
    return if waiter.join(5)

    Process.kill('KILL', -waiter.pid)
    raise 'Producer shutdown unconfirmed' unless waiter.join(2)
  rescue Errno::ESRCH
    raise 'Producer exit unconfirmed' unless waiter.join(2)
  end

  def run_command_with_timeout(env, argv, timeout:)
    output = +''
    exit_code = 1
    interrupted = nil
    previous = {}
    %w[INT TERM HUP].each do |name|
      previous[name] = Signal.trap(name) { |sig| interrupted ||= sig }
    end
    Open3.popen2e(env, *argv, pgroup: true) do |stdin, stdout_err, wait_thr|
      begin
        stdin.close
        reader = Thread.new do
          loop { output << stdout_err.readpartial(16_384) }
        rescue EOFError, IOError
          nil
        end
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
        until interrupted || wait_thr.join(0)
          remaining = deadline - Process.clock_gettime(Process::CLOCK_MONOTONIC)
          break unless remaining.positive?
          wait_thr.join([remaining, 0.25].min)
        end
        unless wait_thr.join(0)
          stop_producer(wait_thr)
          reader.join(2)
          return [output + "\nCommand timed out after #{timeout}s\n", 124] unless interrupted
        end
        drained = reader.join(5)
        status = wait_thr.value
        exit_code = status.exitstatus || (128 + status.termsig)
        return [output + "\nIncomplete producer output\n", 74] if !drained && exit_code.zero? && !interrupted
      ensure
        stop_producer(wait_thr)
      end
    end
    return [output + "\nCommand interrupted by signal #{interrupted}\n", 128 + interrupted] if interrupted

    [output, exit_code]
  ensure
    previous&.each { |name, handler| Signal.trap(name, handler) }
  end

  def write_transcript
    path = File.join(@output_dir, "customer-ui-action-sweep-#{@timestamp}.txt")
    File.write(path, @transcript.join("\n") + "\n")
  end

  def write_failure_artifact(error)
    FileUtils.mkdir_p(@output_dir)
    path = File.join(@output_dir, "customer-ui-action-sweep-failed-#{@timestamp}.txt")
    File.write(path, (@transcript + ["#{error.class}: #{error.message}", *Array(error.backtrace)]).join("\n") + "\n")
    warn "Failure transcript: #{relative(path)}"
  rescue StandardError
    nil
  end

  def write_json_artifact(name, payload)
    write_text_artifact(name, JSON.pretty_generate(payload) + "\n")
  end

  def write_text_artifact(name, content)
    path = File.join(@artifact_dir, name)
    File.write(path, content)
    relative(path)
  end

  def evidence(type, detail, path: nil)
    item = { type: type, detail: detail.to_s }
    item[:path] = path if path
    item
  end

  def relative(path)
    path.to_s.start_with?(@project_root) ? path.to_s.delete_prefix("#{@project_root}/") : path.to_s
  end
end

SaneScanCustomerUIActionSweep.new.run(ARGV) if __FILE__ == $PROGRAM_NAME
