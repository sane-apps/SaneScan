# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'minitest/autorun'
require 'time'
require 'zlib'
require 'tmpdir'
require_relative 'customer_ui_action_sweep'

CONTRACT_LIB = File.expand_path('~/SaneApps/infra/SaneProcess/scripts/sanemaster/customer_ui_contract.rb')
require CONTRACT_LIB if File.exist?(CONTRACT_LIB)

class CustomerUIActionSweepTest < Minitest::Test
  def test_connected_device_alone_cannot_prove_a_camera_scan
    sweep = SaneScanCustomerUIActionSweep.new
    sweep.define_singleton_method(:invoke_command) { |*| ['Connected iPhone', 0] }
    assert_equal 'unknown', sweep.send(:product_quality_blocker_for, 'core-scan-01')[:status]
  end

  def test_free_library_keeps_donate_optional
    sweep = SaneScanCustomerUIActionSweep.new(project_root: SOURCE)
    sweep.send(:load_manifest!)
    id = 'free-library-donation-actions'
    guard = SaneScanCustomerUIActionSweep::ACTION_GUARDS.fetch(id)
    guard.each { |kind, checks| sweep.send(:verify_expected_strings, id, kind, checks) }
    assert_includes guard[:tests].map(&:last), 'XCTAssertFalse(app.buttons["Upgrade"].exists)'
    assert_includes guard[:source].map(&:last), 'quota: library.quota(hasPro: true)'
    assert_includes guard[:source].map(&:last), '.accessibilityIdentifier("sticky-donate")'
    assert_equal 'unknown', sweep.send(:product_quality_blocker_for, 'monetization-03')[:status]
  end

  def test_workflow_receipt_and_invalid_json
    sweep = SaneScanCustomerUIActionSweep.new
    assert_equal false, sweep.send(:parse_contract, "SANEMASTER_WORKFLOW_RECEIPT=abc\n{\"ok\":false}\n").fetch('ok')
    assert_raises(JSON::ParserError) { sweep.send(:parse_contract, 'no report') }
  end

  def test_xcuitest_driver_covers_all_mini_click_actions
    driver = File.read(File.join(SOURCE, 'UITests', 'SaneScanUITests.swift'))
    assert_includes driver, 'func testCustomerUIActionSweepObservations()'
    assert_includes driver, 'SANESCAN_OBSERVATIONS_PATH'
    %w[
      empty-library-scan-import-actions
      fixture-library-detail-export-actions
      free-library-donation-actions
    ].each do |action_id|
      assert_includes driver, "\"#{action_id}\""
    end
  end

  # A staging copy has no app checkout. Only selected read-only source files are
  # copied into synthetic repositories. Every command, booking and lease is fake.
  STAGING = File.expand_path('..', __dir__)
  SOURCE = File.file?(File.join(STAGING, '.saneprocess')) ? STAGING : File.expand_path('~/SaneApps/apps/SaneScan')
  TYPES = %w[iPhone-16e iPhone-17-Pro-Max iPad-Pro-13-inch-M5-12GB].freeze
  IDS = %w[488BA822-3091-4E4D-AA37-B0D55F80ECEB 1D8AAD40-D59C-4086-A133-A245B3647540 7FA76D28-E039-45AF-9D6E-1486D37CED6D].freeze
  RUNNER = SaneScanCustomerUIActionSweep
  RUNTIME = 'com.apple.CoreSimulator.SimRuntime.iOS-27-2'

  def test_interrupt_stops_separate_producer_group_and_restores_trap
    Dir.mktmpdir do |dir|
      marker = File.join(dir, 'closed')
      guard = Signal.trap('TERM', 'IGNORE')
      begin
        script = 'trap \'echo closed > "$1"; exit 0\' TERM; kill -TERM "$PPID"; sleep 9'
        output, status = RUNNER.new.send(:run_command_with_timeout, {}, ['/bin/bash', '-c', script, 'test', marker], timeout: 5)
        assert_equal 143, status
        assert_includes output, 'interrupted by signal'
        assert_equal 'closed', File.read(marker).strip
        assert_equal 'IGNORE', Signal.trap('TERM', guard)
      ensure
        Signal.trap('TERM', guard)
      end
    end
  end

  def test_timeout_and_normal_process_have_distinct_statuses
    runner = RUNNER.new
    assert_equal ['intact', 7], runner.send(:run_command_with_timeout, {}, ['/bin/bash', '-c', 'printf intact; exit 7'], timeout: 3)
    output, status = runner.send(:run_command_with_timeout, {}, ['/bin/sleep', '6'], timeout: 0.15)
    assert_equal 124, status
    assert_includes output, 'timed out'
  end

  def test_shared_simulator_missing_booking_or_conflicting_override_refused_before_xcode
    with_repo do |dir|
      failure(dir, 0, args: [])
      assert_empty @calls
      [{ 'SANE_TEST_SIMULATOR' => nil }, { 'SANE_SIM_RUN' => '0' }, { 'SANE_SIM_JOB' => '1' },
       { 'SANE_HEAVY_LOCK_HELD' => '42' }, { 'SANESCAN_SIMULATOR_UDID' => IDS[1] },
       { 'SANESCAN_SIMULATOR_NAME' => 'iPhone 17 Pro' }].each do |overrides|
        failure(dir, 0, overrides: overrides)
        assert_empty @calls
      end
      %i[expired parent missing booted shared_name wrong_type].each do |mode|
        failure(dir, 0, mode: mode)
        refute @calls.any? { |cmd| cmd.first == 'xcodebuild' }
      end
    end
  end

  def test_failure_status_retained_no_shared_shutdown_or_success_record
    with_repo do |dir|
      failure(dir, 1, mode: :timeout, status: 124)
      assert_equal 124, JSON.parse(File.read(File.join(@last_path, 'xcodebuild.json')))['exit_status']
      failure(dir, 1, mode: :failed, status: 65)
      record = JSON.parse(File.read(File.join(@last_path, 'xcodebuild.json')))
      assert_equal 65, record['exit_status']
      assert @closed
      assert_empty @calls.select { |args| args.intersect?(%w[delete shutdown erase boot]) }
      assert_includes File.read(File.join(@last_path, 'xcuitest-runtime.log')), 'TEST SUCCEEDED'
      refute File.exist?(File.join(@last_path, 'device-proof.json'))
      assert_includes @calls.last, "platform=iOS Simulator,id=#{IDS[1]}"
      assert_includes @calls.last, "-only-testing:#{RUNNER::XCUITEST_IDENTIFIER}"
      assert_includes @calls.last, 'CODE_SIGNING_ALLOWED=NO'
      assert_equal 'NO', @calls.last[@calls.last.index('-parallel-testing-enabled') + 1]
      assert_equal '2', @calls.last[@calls.last.index('-jobs') + 1]
    end
  end

  def test_partial_misleading_or_stale_evidence_cannot_pass
    with_repo do |dir|
      %i[skipped wrong_log_device wrong_udid failed_payload stale_payload future_payload missing_action duplicate_action
         empty_events bad_event missing_ocr no_share no_return missing_shot wrong_size stale_shot linked_shot
         identical_shots marketing_shot corrupt_png missing_ax missing_result cleanup].each do |mode|
        failure(dir, 0, mode: mode)
        refute File.exist?(File.join(@last_path, 'device-proof.json')), mode.to_s
      end
      failure(dir, 0, mode: :source_changed)
    end
  end

  def test_store_picture_may_match_only_the_app_code_it_was_committed_with
    with_repo do |dir|
      sweep = RUNNER.new(project_root: dir)
      picture = File.join(dir, 'docs/images/screenshot-ios-01-dark.png')
      sha = Digest::SHA256.file(picture).hexdigest
      assert_includes sweep.send(:stale_store_hashes), sha, 'without its own history every Store picture is refused'
      git = ->(*args) { assert system('git', '-C', dir, '-c', 'user.name=t', '-c', 'user.email=t@example.com', '-c', 'core.hooksPath=/dev/null', *args, out: File::NULL) }
      git.call('init', '-q')
      git.call('add', '-A')
      git.call('commit', '-qm', 'pictures and code')
      assert_empty sweep.send(:stale_store_hashes)
      File.open(File.join(dir, 'iOS/Views/ContentView.swift'), 'a') { |f| f.puts '// changed' }
      assert_includes sweep.send(:stale_store_hashes), sha, 'changed code, not yet committed'
      git.call('commit', '-qam', 'later code')
      assert_includes sweep.send(:stale_store_hashes), sha, 'changed code, committed'
    end
  end

  def test_three_explicit_sweeps_recheck_source_and_each_saved_file_with_no_release_writes
    with_repo do |dir|
      prior = seed_receipts(dir)
      dirs = 3.times.map { |i| capture(dir, i) }
      assert_includes check_captures(dir, dirs), 'Verified 3 device captures'
      assert_equal prior, receipt_bytes(dir)
      assert_fails_check(dir, dirs.take(2))
      assert_fails_check(dir, [dirs[0], dirs[0], dirs[2]])
      assert_fails_check(dir, dirs, at: Time.now.utc + 13 * 3600)
      producer = File.join(dirs[0], 'xcodebuild.json')
      original = File.mtime(producer)
      File.utime(original - 100, original - 100, producer)
      assert_fails_check(dir, dirs)
      File.utime(original, original, producer)
      assert_includes check_captures(dir, dirs), 'Verified 3 device captures'
      file = File.join(dirs[0], 'runtime-screenshots/contract-detail.png')
      data = File.binread(file)
      File.binwrite(file, png(1170, 2532, 'replacement'))
      assert_fails_check(dir, dirs)
      File.binwrite(file, data)
      File.open(File.join(dir, 'Core/OpenSourceRelease.swift'), 'a') { |f| f.puts '// changed' }
      assert_fails_check(dir, dirs)
      assert_equal prior, receipt_bytes(dir)
    end
  end

  def test_explicit_capture_does_not_require_or_use_store_images
    with_repo do |dir|
      File.rename(File.join(dir, 'docs/images'), File.join(dir, 'docs/withheld'))
      path = capture(dir, 2, args: [], overrides: { 'SANESCAN_CAPTURE_ONLY' => '1', 'SANESCAN_SIMULATOR_UDID' => IDS[2] })
      proof = JSON.parse(File.read(File.join(path, 'device-proof.json')))
      assert_equal 'ipad', proof.fetch('role')
      assert_equal 'pending', proof.fetch('review')
      assert_equal 'held', proof.fetch('release')
      assert_equal 10, proof.fetch('screenshots').size
      proof.fetch('screenshots').each_value do |shot|
        assert_equal [2064, 2752], shot.values_at('width', 'height')
        assert_includes shot.fetch('path'), '/runtime-screenshots/'
      end
      assert_equal [nil, nil], receipt_bytes(dir)
    end
  end

  def test_full_sweep_produces_observed_transcript_accepted_by_shared_contract
    with_repo do |dir|
      prior = [capture(dir, 0), capture(dir, 2)]
      capture(dir, 1, args: ['--with-device-proofs', *prior])
      receipt = JSON.parse(receipt_bytes(dir).first)
      assert_equal 3, receipt.dig('evidence', 'device_proofs').size
      assert_equal 'passed', receipt['status']
      assert_equal 'needs_review', receipt.dig('product_quality_review', 'status')
      %w[core-scan-01 monetization-03].each do |id|
        assert_equal 'unknown', receipt.dig('product_quality_review', 'items').find { |item| item['id'] == id }['status']
      end
      transcript_rel = receipt.dig('evidence', 'mini_click_transcript')
      transcript = JSON.parse(File.read(File.join(dir, transcript_rel)))
      assert_equal 'xcuitest_runtime_observations', transcript['proof_type']
      assert_equal 4, transcript['actions'].length
      transcript['actions'].first(3).each do |action|
        assert_includes action.fetch('screenshot'), '/runtime-screenshots/'
        assert_equal action.fetch('runtime_screenshot'), action.fetch('screenshot')
        screenshot = receipt.dig('action_results', action['id'], 'evidence').find { |ev| ev['type'] == 'screenshot' }
        assert_equal action.fetch('screenshot'), screenshot.fetch('path')
      end

      harness = contract_harness
      next unless harness

      Dir.chdir(dir) do
        manifest = YAML.safe_load(File.read('Tests/CustomerUIActions.yml'), aliases: false)
        required = Array(manifest['actions']).reject { |a| a['release_required'] == false }
        assert_equal [], harness.send(:customer_ui_declared_artifact_issues, transcript_rel, label: 'mini_click')
        assert_equal [], harness.send(:customer_ui_action_result_issues, required, receipt)
        assert_equal [], harness.send(
          :customer_ui_receipt_issues,
          app_name: 'SaneScan',
          manifest_sha: Digest::SHA256.file('Tests/CustomerUIActions.yml').hexdigest,
          source_fingerprint: 'fixture-fingerprint',
          required_actions: required,
          manifest: manifest,
          receipt: receipt,
          strict_visual: true
        )
      end
    end
  end

  def test_contract_validation_failure_restores_prior_receipts
    with_repo do |dir|
      prior = seed_receipts(dir)
      dirs = [capture(dir, 0), capture(dir, 2)]
      failure(dir, 1, mode: :reject, args: ['--with-device-proofs', *dirs])
      assert_equal 2, @contract_calls
      assert_equal prior, receipt_bytes(dir)
    end
  end

  def test_store_requires_review_and_correct_delivered_bytes
    with_repo do |dir|
      sweep = SaneScanCustomerUIActionSweep.new(project_root: dir)
      sweep.send(:verify_screenshot_evidence!)
      sweep.send(:verify_store_evidence!)
      File.open(File.join(dir, 'docs/images/screenshot-ipad-04-dark.png'), 'ab') { |f| f.write('changed') }
      assert_raises(RuntimeError) { sweep.send(:verify_store_evidence!) }
      File.unlink(File.join(dir, 'outputs/customer-ui/app-store-screenshot-review.json'))
      assert_raises(RuntimeError) { sweep.send(:verify_store_evidence!) }
    end
  end

  private

  def with_env(overrides)
    saved = overrides.keys.to_h { |key| [key, ENV[key]] }
    overrides.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
    yield
  ensure
    saved.each { |key, value| value.nil? ? ENV.delete(key) : ENV[key] = value }
  end

  def contract_harness
    return nil unless defined?(SaneMasterModules::CustomerUIContract)

    Class.new { include SaneMasterModules::CustomerUIContract }.new
  end

  def setup_temp_repo(dir)
    root = SOURCE
    files = %w[
      .saneprocess
      project.yml
      SaneScan.xcodeproj/project.pbxproj
      SaneScan.xcodeproj/xcshareddata/xcschemes/SaneScan.xcscheme
      PRIVACY.md
      Tests/CustomerUIActions.yml
      Tests/ScanQuotaTests.swift
      UITests/SaneScanUITests.swift
      SaneScan/SaneScanApp.swift
      Core/OpenSourceRelease.swift
      Core/Services/ScanLibraryFixtures.swift
      Core/Services/PurchaseManager.swift
      iOS/Views/ContentView.swift
      iOS/Views/DocumentDetailView.swift
      iOS/Views/PaywallView.swift
      iOS/Views/ScanSheets.swift
      iOS/Views/ShareSheet.swift
      website/privacy/index.html
      scripts/customer_ui_action_sweep.rb
    ]
    files.each do |rel|
      src = File.join(rel == 'scripts/customer_ui_action_sweep.rb' ? STAGING : root, rel)
      next unless File.exist?(src)

      dst = File.join(dir, rel)
      FileUtils.mkdir_p(File.dirname(dst))
      FileUtils.cp(src, dst)
    end
    images = %w[ios ipad].flat_map { |kind| (1..4).map { |n| format('docs/images/screenshot-%s-%02d-dark.png', kind, n) } }
    FileUtils.mkdir_p(File.join(dir, 'docs/images'))
    shots = images.to_h do |file|
      path = File.join(dir, file)
      File.binwrite(path, png(1170, 2532, file))
      [file, { id: "test-#{File.basename(file)}", reviewed_sha256: Digest::SHA256.file(path).hexdigest,
               attributes: { assetDeliveryState: { state: 'COMPLETE' }, sourceFileChecksum: Digest::MD5.file(path).hexdigest } }]
    end
    path = File.join(dir, 'outputs/customer-ui/app-store-screenshot-review.json')
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, JSON.generate(app_id: '6770391054', reviewed: true, screenshots: shots))
  end

  def with_repo
    scratch = STAGING == SOURCE ? File.join(STAGING, 'outputs') : STAGING
    FileUtils.mkdir_p(scratch)
    Dir.mktmpdir('sanescan-fixture-', scratch) do |dir|
      setup_temp_repo(dir)
      yield dir
    end
  end

  def receipt_paths(dir)
    %w[.sane outputs].map { |d| File.join(dir, d, 'customer_ui_action_receipt.json') }
  end

  def receipt_bytes(dir)
    receipt_paths(dir).map { |p| File.binread(p) if File.file?(p) }
  end

  def seed_receipts(dir)
    receipt_paths(dir).each_with_index do |p, i|
      FileUtils.mkdir_p(File.dirname(p))
      File.write(p, JSON.generate(prior: i))
    end
    receipt_bytes(dir)
  end

  def lossless_chunk(type, data)
    [data.bytesize].pack('N') + type + data + [Zlib.crc32(type + data)].pack('N')
  end

  def png(width, height, name)
    @png_cache ||= {}
    @png_cache[[width, height, name]] ||= begin
      line = "\0".b + Digest::SHA256.digest(name) * (width / 256 + 1)
      pixels = line.byteslice(0, 1 + (width + 7) / 8) * height
      "\x89PNG\r\n\x1A\n".b + lossless_chunk('IHDR', [width, height, 1, 0, 0, 0, 0].pack('NNCCCCC')) +
        lossless_chunk('IDAT', Zlib::Deflate.deflate(pixels, 1)) + lossless_chunk('IEND', ''.b)
    end
  end

  def failure(dir, index, status: 1, **options)
    error = assert_raises(SystemExit, options.inspect) { capture(dir, index, **options) }
    assert_equal status, error.status, options.inspect
  end

  def check_captures(dir, dirs, at: Time.now.utc)
    sweep = RUNNER.new(project_root: dir, host_provider: -> { 'Stephans-Mac-mini.local' }, user_provider: -> { 'stephansmac' },
                       now_proc: -> { at }, command_runner: ->(*) { flunk 'Offline proof checker invoked a command' })
    capture_io { sweep.run(['--check-device-proofs', *dirs]) }.first
  end

  def assert_fails_check(dir, dirs, **params)
    assert_equal 1, assert_raises(SystemExit) { check_captures(dir, dirs, **params) }.status
  end

  def capture(dir, index, mode: :ok, args: ['--capture-device'], overrides: {})
    @calls = []
    @closed = false
    @contract_calls = 0
    @device = { udid: IDS[index], name: "SaneScan #{format('%012x', index)}", state: 'Shutdown',
                isAvailable: true, deviceTypeIdentifier: RUNNER::DEVICE_PREFIX + TYPES[index] }
    @device[:state] = 'Booted' if mode == :booted
    @device[:name] = 'Personal iPhone' if mode == :shared_name
    @device[:deviceTypeIdentifier] += '-unsupported' if mode == :wrong_type
    runner = lambda do |env, argv, timeout:|
      @calls << argv
      case argv.first
      when '/bin/ps'
        parent = "301 /usr/bin/python3 -IB #{RUNNER::FRESH_HELPER} --fresh-simulator SaneScan #{RUNTIME} #{@device[:deviceTypeIdentifier]} -- ruby"
        [mode == :parent ? '300 /bin/sh' : parent, 0]
      when 'xcrun'
        assert_equal %w[xcrun simctl list devices available --json], argv
        personal = @device.merge(udid: 'OTHER', name: 'iPhone 17 Pro')
        [JSON.generate(devices: { RUNTIME => mode == :missing ? [personal] : [personal, @device] }), 0]
      when 'xcodebuild'
        make_capture(dir, index, mode, env, argv)
      else
        assert_includes argv, 'customer_ui_contract'
        @contract_calls += 1
        issues = mode == :reject && @contract_calls == 2 ? ['simulated contract rejection'] : []
        [JSON.generate(ok: issues.empty?, issues: issues, source_fingerprint: 'fixture-fingerprint',
                       manifest_sha256: Digest::SHA256.file(File.join(dir, 'Tests/CustomerUIActions.yml')).hexdigest), 0]
      end
    end
    sweep = RUNNER.new(project_root: dir, command_runner: runner, host_provider: -> { 'Stephans-Mac-mini.local' },
                       user_provider: -> { 'stephansmac' })
    @last_path = sweep.instance_variable_get(:@artifact_dir)
    sweep.define_singleton_method(:managed_booking) do
      { 'job' => 301, 'holder' => 300, 'until' => Time.now.to_i + (mode == :expired ? -500 : 3600) }
    end
    lease = Object.new
    lease.define_singleton_method(:mini_test_options) { |*, **| ['FAKE_LEASE=YES'] }
    closed = -> { @closed = true }
    lease.define_singleton_method(:close_mini_test_scratch) { closed.call; mode != :cleanup }
    sweep.define_singleton_method(:build_lease) { lease }
    environment = { 'SANE_SIM_RUN' => '1', 'SANE_TEST_SIMULATOR' => IDS[index], 'SANE_SIM_JOB' => '301',
                    'SANE_HEAVY_LOCK_HELD' => '300', 'SANESCAN_SIMULATOR_NAME' => nil,
                    'SANESCAN_SIMULATOR_UDID' => nil, 'SANESCAN_CAPTURE_ONLY' => nil }
    with_env(environment.merge(overrides)) { capture_io { sweep.run(args) } }
    @last_path
  end

  def make_capture(dir, index, mode, env, argv)
    assert_includes argv, 'FAKE_LEASE=YES'
    obs = env.fetch('TEST_RUNNER_SANESCAN_OBSERVATIONS_PATH')
    shots = env.fetch('TEST_RUNNER_SANESCAN_SCREENSHOT_DIR')
    ax = env.fetch('TEST_RUNNER_SANESCAN_ACCESSIBILITY_DIR')
    bundle = argv[argv.index('-resultBundlePath') + 1]
    Dir.mkdir(bundle)
    File.write(File.join(bundle, 'Info.plist'), 'fixture result') unless mode == :missing_result
    RUNNER::AX_SNAPSHOTS.each { |n| File.write(File.join(ax, "#{n}.txt"), 'fixture hierarchy') } unless mode == :missing_ax
    payload = sample_observations(index)
    _, width, height = RUNNER::DEVICE_SIZES.fetch(TYPES[index])
    names = payload.fetch('actions').map { |r| r.fetch('id') } + RUNNER::AUDIT_SHOTS
    names.each do |name|
      next if mode == :missing_shot && name == '05-share-sheet'

      path = File.join(shots, "#{name}.png")
      File.binwrite(path, png(mode == :wrong_size ? 850 : width, height, mode == :identical_shots ? 'same' : name))
      File.utime(Time.now - 90, Time.now - 90, path) if mode == :stale_shot
      File.link(path, "#{path}.copy") if mode == :linked_shot
    end
    case mode
    when :corrupt_png
      File.open(File.join(shots, 'contract-detail.png'), 'r+b') do |f|
        f.seek(300)
        f.write('corrupt capture')
      end
    when :wrong_udid then payload['simulator_udid'] = IDS[2]
    when :failed_payload then payload['status'] = 'failed'
    when :future_payload then payload['completed_at'] = (Time.now.utc + 30).iso8601
    when :stale_payload then payload['started_at'] = (Time.now.utc - 30).iso8601
    when :missing_action then payload['actions'].pop
    when :duplicate_action then payload['actions'] << payload['actions'].first
    when :empty_events then payload['actions'].first['events'] = []
    when :bad_event then payload['actions'].first['events'].first['observed_after'] = {}
    when :missing_ocr then payload['actions'][1]['events'][1]['observed_after']['recognized_text_sample'] = ''
    when :no_share then payload['actions'][1]['events'][2]['observed_after']['share_sheet_opened'] = false
    when :no_return then payload['actions'][2]['events'][2]['observed_after']['returned_to_library'] = false
    when :source_changed then File.open(File.join(dir, 'iOS/Views/ContentView.swift'), 'a') { |f| f.puts '// changed' }
    when :marketing_shot then FileUtils.cp(File.join(dir, 'docs/images/screenshot-ios-01-dark.png'), File.join(shots, 'contract-detail.png'))
    end
    File.write(obs, JSON.generate(payload))
    return ['Command timed out', 124] if mode == :timeout

    test_log = RUNNER::PROOF_TESTS.map { |name| "Test Case '-[SaneScanUITests.SaneScanUITests #{name}]' passed (1.5 seconds)." }
    test_log.pop if mode == :skipped
    udid = mode == :wrong_log_device ? IDS[2] : IDS[index]
    ["xcodebuild -destination \"platform=iOS Simulator,id=#{udid}\" test\n#{test_log.join("\n")}\n** TEST SUCCEEDED **\n",
     mode == :failed ? 65 : 0]
  end

  def sample_observations(index)
    stamp = Time.now.utc.iso8601
    controls = { donate_card_only: true, free_status_visible: true, upgrade_button_exists: false,
                 scan_button_exists: true, import_button_exists: true }
    actions = {
      'empty-library-scan-import-actions' => [
        ['empty-library', { empty_title_visible: true, scan_button_exists: true, import_button_exists: true }],
        ['scan-button', { scanner_flow_opened: true, target_environment: 'simulator', scanner_route: 'photos_picker_fallback_on_simulator' }],
        ['import-button', { photo_picker_opened: true }]
      ],
      'fixture-library-detail-export-actions' => [
        ['library-view', { library_view_visible: true, fixture_titles: ['Contract Packet', 'Tax Receipt', 'Clinic Intake Form'] }],
        ['Contract Packet', { scan_page_image_exists: true, recognized_text_exists: true, export_button_exists: true,
                              recognized_text_sample: 'INDEPENDENT SERVICES AGREEMENT' }],
        ['export-button', { share_sheet_opened: true }]
      ],
      'free-library-donation-actions' => [
        ['library-view', controls],
        ['Contract Packet', { detail_opened: true, detail_done_exists: true }],
        ['detail-done', controls.merge(returned_to_library: true)]
      ]
    }.map do |id, steps|
      events = steps.map do |target, fields|
        { timestamp: stamp, action: 'tap', target: target, result: 'passed', observed_after: fields }
      end
      { id: id, status: 'passed', started_at: stamp, completed_at: stamp, runtime_screenshot: "#{id}.png",
        events: events, observed_outputs: ["Observed native completion for #{id}."] }
    end
    JSON.parse(JSON.generate(schema_version: 1, runner: RUNNER::XCUITEST_RUNNER_NAME, app: 'SaneScan',
                             device_name: @device[:name], system_name: index == 2 ? 'iPadOS' : 'iOS', system_version: '27.2',
                             simulator_udid: IDS[index], started_at: stamp, completed_at: stamp, status: 'passed', actions: actions))
  end
end
