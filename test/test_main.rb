# frozen_string_literal: true

# ─── Coverage (must start before loading main.rb) ─────────────────────────────
unless defined?(Coverage) && Coverage.running?
  require 'coverage'
  Coverage.start
end

# ─── Dependencies ─────────────────────────────────────────────────────────────
require 'rspec'
require 'rspec/core/formatters/base_formatter'
require 'open3'
require 'fileutils'
require 'tmpdir'

MAIN_RB      = File.expand_path('../main.rb', __dir__)
PROJECT_ROOT = File.dirname(MAIN_RB)

require MAIN_RB

# ─── Custom Formatter ─────────────────────────────────────────────────────────
class ReadableFormatter < RSpec::Core::Formatters::BaseFormatter
  RSpec::Core::Formatters.register(
    self,
    :example_group_started,
    :example_group_finished,
    :example_passed,
    :example_failed,
    :example_pending,
    :dump_summary
  )

  PASS  = "\e[32;1m[ PASS ]\e[0m"
  FAIL  = "\e[31;1m[ FAIL ]\e[0m"
  ERROR = "\e[31;1m[ERROR ]\e[0m"
  SKIP  = "\e[33;1m[ SKIP ]\e[0m"

  DIVIDER     = "\e[90m#{'─' * 72}\e[0m"
  DIVIDER_FAT = "\e[90m#{'═' * 72}\e[0m"

  def initialize(output)
    super
    @depth    = 0
    @failures = []
    @counts   = { passed: 0, failed: 0, pending: 0 }
  end

  # Top-level describe groups cycle through distinct colors
  GROUP_COLORS = [
    "\e[34;1m",  # bold blue
    "\e[35;1m",  # bold magenta
    "\e[36;1m",  # bold cyan
    "\e[33;1m",  # bold yellow
  ].freeze

  def example_group_started(notification)
    group = notification.group
    if group.parent_groups.size <= 1
      output.puts if @depth.zero?
      color = GROUP_COLORS[@depth % GROUP_COLORS.size]
      output.puts "  #{color}#{group.description}\e[0m"
    else
      output.puts "    #{'  ' * (@depth - 1)}\e[90m▸ \e[0m\e[37m#{group.description}\e[0m"
    end
    @depth += 1
  end

  def example_group_finished(_notification)
    @depth -= 1 if @depth > 0
  end

  def example_passed(notification)
    @counts[:passed] += 1
    print_example(PASS, notification.example)
  end

  def example_failed(notification)
    @counts[:failed] += 1
    ex    = notification.example
    exc   = ex.execution_result.exception
    badge = exc.is_a?(RSpec::Expectations::ExpectationNotMetError) ? FAIL : ERROR
    print_example(badge, ex)
    @failures << notification
  end

  def example_pending(notification)
    @counts[:pending] += 1
    ex = notification.example
    output.puts "    #{'  ' * [0, @depth - 1].max}#{SKIP}  #{ex.description}"
  end

  def dump_summary(notification)
    output.puts
    output.puts DIVIDER_FAT

    unless @failures.empty?
      output.puts "\n  \e[1;31mFailures:\e[0m\n"
      @failures.each_with_index do |n, i|
        ex  = n.example
        exc = ex.execution_result.exception
        output.puts "  \e[1m#{i + 1}) #{ex.full_description}\e[0m"
        exc.message.lines.first(6).each do |line|
          output.puts "     \e[31m#{line.rstrip}\e[0m"
        end
        output.puts "     \e[90m# #{ex.location}\e[0m"
        output.puts
      end
      output.puts DIVIDER
    end

    t   = notification.examples.size
    p   = @counts[:passed]
    f   = @counts[:failed]
    s   = @counts[:pending]
    sec = format('%.3fs', notification.duration)

    parts = ["\e[32m#{p} passed\e[0m"]
    parts << "\e[31m#{f} failed\e[0m"  if f > 0
    parts << "\e[33m#{s} pending\e[0m" if s > 0

    overall = f.zero? ? "\e[32;1m✔  All #{t} tests passed\e[0m" : "\e[31;1m✖  #{f} of #{t} tests failed\e[0m"
    output.puts "\n  #{overall}"
    output.puts "  #{parts.join('  |  ')}  \e[90m(#{sec})\e[0m"
    output.puts DIVIDER_FAT
  end

  private

  def print_example(badge, example)
    indent = '  ' * [0, @depth - 1].max
    time   = format('%.3fs', example.execution_result.run_time)
    output.puts "    #{indent}#{badge}  #{example.description}  \e[90m(#{time})\e[0m"
  end
end

# ─── Helpers ──────────────────────────────────────────────────────────────────

FAKE_TAG = '9.9.9.9999'

# Writes fake `curl`, `unzip` and `rm` executables into <root>/bin so main.rb
# can run end-to-end without network access or the real SonarQube toolchain.
# Every call is appended to <root>/calls.log as "<tool> <args>".
#   curl  : GitHub "latest" lookup prints {"tag_name": FAKE_TAG}; downloads
#           just touch the -o target.
#   unzip : creates <dest>/sonar-scanner-<version>/bin/sonar-scanner, a fake
#           scanner that logs its args and working directory.
#   rm    : only logs (nothing is deleted).
def install_fake_toolchain(root)
  bin = File.join(root, 'bin')
  FileUtils.mkdir_p(bin)
  log = File.join(root, 'calls.log')

  File.write(File.join(bin, 'curl'), <<~SH)
    #!/bin/sh
    echo "curl $*" >> "#{log}"
    case "$*" in
      *api.github.com*) echo '{"tag_name":"#{FAKE_TAG}"}' ;;
    esac
    while [ $# -gt 0 ]; do
      if [ "$1" = "-o" ]; then : > "$2"; fi
      shift
    done
    exit 0
  SH

  File.write(File.join(bin, 'unzip'), <<~'SH'.gsub('__LOG__', log))
    #!/bin/sh
    echo "unzip $*" >> "__LOG__"
    zip=""; dest=""
    while [ $# -gt 0 ]; do
      case "$1" in
        -d) dest="$2"; shift ;;
        *.zip) zip="$1" ;;
      esac
      shift
    done
    version=$(basename "$zip" .zip | sed 's/^sonar-scanner-cli-//')
    mkdir -p "$dest/sonar-scanner-$version/bin"
    scanner="$dest/sonar-scanner-$version/bin/sonar-scanner"
    printf '#!/bin/sh\necho "sonar-scanner $* (cwd=$(pwd -P))" >> "__LOG__"\n' > "$scanner"
    chmod +x "$scanner"
  SH

  File.write(File.join(bin, 'rm'), <<~SH)
    #!/bin/sh
    echo "rm $*" >> "#{log}"
  SH

  %w[curl unzip rm].each { |t| File.chmod(0o755, File.join(bin, t)) }
  bin
end

def read_calls(root)
  path = File.join(root, 'calls.log')
  File.exist?(path) ? File.read(path).lines.map(&:chomp) : []
end

# Run main.rb in a subprocess with the fake toolchain on PATH.
# Unset keys by passing nil as value. An optional block receives the fake
# bin dir so a test can replace one of the tools before main.rb runs.
def run_main(root, env = {})
  bin = install_fake_toolchain(root)
  yield bin if block_given?
  repo = File.join(root, 'repo')
  temp = File.join(root, 'temp')
  FileUtils.mkdir_p([repo, temp])

  clean_env = {
    'PATH'                      => "#{bin}:#{ENV.fetch('PATH', '')}",
    'AC_REPOSITORY_DIR'         => repo,
    'AC_TEMP_DIR'               => temp,
    'AC_SONAR_PARAMETERS'       => nil,
    'AC_SONAR_EXTRA_PARAMETERS' => nil,
    'AC_SONAR_VERSION'          => nil
  }.merge(env)
  # Keep nil values: Open3.capture3 treats a nil value as "unset this variable
  # in the child", which isolates the missing-variable tests from the ambient
  # environment.
  Open3.capture3(clean_env, "ruby #{MAIN_RB}")
end

# Runs a real `sh -c "exit <code>"` so $? carries the given exit status,
# without touching any real toolchain.
def fake_status(code)
  Kernel.system("exit #{code}")
end

# ─── Tests ────────────────────────────────────────────────────────────────────

RSpec.describe '#env_has_key' do
  around do |example|
    old = ENV['_TEST_VAR']
    example.run
    ENV['_TEST_VAR'] = old
  end

  it 'returns the value when the key is set' do
    ENV['_TEST_VAR'] = 'hello'
    expect(env_has_key('_TEST_VAR')).to eq('hello')
  end

  it 'aborts with a message when the key is missing' do
    ENV.delete('_TEST_VAR')
    expect { env_has_key('_TEST_VAR') }
      .to raise_error(SystemExit) { |e| expect(e.status).not_to eq(0) }
      .and output("Missing _TEST_VAR.\n").to_stderr
  end

  it 'aborts with a message when the value is an empty string' do
    ENV['_TEST_VAR'] = ''
    expect { env_has_key('_TEST_VAR') }
      .to raise_error(SystemExit)
      .and output("Missing _TEST_VAR.\n").to_stderr
  end
end

# ─────────────────────────────────────────────────────────────────────────────

RSpec.describe '#run_command' do
  before { allow($stdout).to receive(:puts) }

  it 'logs and runs the given command, returning nil on success' do
    allow(self).to receive(:system).and_return(true)
    expect(run_command('sonar-scanner -X')).to be_nil
    expect(self).to have_received(:system).with('sonar-scanner -X')
    expect($stdout).to have_received(:puts).with('@@[command] sonar-scanner -X')
  end

  it 'exits with the command exit status when it fails' do
    allow(self).to receive(:system) { fake_status(3) }
    expect { run_command('sonar-scanner') }
      .to raise_error(SystemExit) { |e| expect(e.status).to eq(3) }
  end

  it 'exits non-zero when the command is an empty string' do
    allow(self).to receive(:system) { fake_status(127) }
    expect { run_command('') }.to raise_error(SystemExit) { |e| expect(e.status).to eq(127) }
    expect(self).to have_received(:system).with('')
  end

  it 'raises TypeError when the command is nil' do
    expect { run_command(nil) }.to raise_error(TypeError)
  end
end

# ─────────────────────────────────────────────────────────────────────────────

RSpec.describe '#download_cli' do
  let(:tmpdir) { Dir.mktmpdir('sonar_download_test') }
  let(:commands) { [] }

  around do |example|
    old = ENV['AC_TEMP_DIR']
    example.run
    ENV['AC_TEMP_DIR'] = old
  end

  before do
    allow($stdout).to receive(:puts)
    allow(self).to receive(:run_command) { |cmd| commands << cmd }
  end
  after { FileUtils.rm_rf(tmpdir) }

  it 'downloads, extracts and cleans up the given version, returning the extract path' do
    ENV['AC_TEMP_DIR'] = tmpdir
    expect(download_cli('5.0.1.3006')).to eq("#{tmpdir}/sonar-scanner-5.0.1.3006")
    expect(commands).to eq([
      'curl -L https://binaries.sonarsource.com/Distribution/sonar-scanner-cli/' \
        "sonar-scanner-cli-5.0.1.3006.zip -o #{tmpdir}/sonar-scanner-cli-5.0.1.3006.zip",
      "unzip -qq -u -o #{tmpdir}/sonar-scanner-cli-5.0.1.3006.zip -d #{tmpdir}",
      "rm  #{tmpdir}/sonar-scanner-cli-5.0.1.3006.zip"
    ])
  end

  it 'composes an empty version segment when version is nil' do
    ENV['AC_TEMP_DIR'] = tmpdir
    expect(download_cli(nil)).to eq("#{tmpdir}/sonar-scanner-")
    expect(commands.first).to end_with("sonar-scanner-cli-.zip -o #{tmpdir}/sonar-scanner-cli-.zip")
  end

  it 'composes an empty version segment when version is an empty string' do
    ENV['AC_TEMP_DIR'] = tmpdir
    expect(download_cli('')).to eq("#{tmpdir}/sonar-scanner-")
  end

  it 'aborts before running any command when AC_TEMP_DIR is missing' do
    ENV.delete('AC_TEMP_DIR')
    expect { download_cli('5.0.1.3006') }
      .to raise_error(SystemExit)
      .and output("Missing AC_TEMP_DIR.\n").to_stderr
    expect(commands).to be_empty
  end

  it 'aborts before running any command when AC_TEMP_DIR is empty' do
    ENV['AC_TEMP_DIR'] = ''
    expect { download_cli('5.0.1.3006') }
      .to raise_error(SystemExit)
      .and output("Missing AC_TEMP_DIR.\n").to_stderr
    expect(commands).to be_empty
  end

  it 'stops at the first failing command and exits with its status' do
    ENV['AC_TEMP_DIR'] = tmpdir
    allow(self).to receive(:run_command).and_call_original
    allow(self).to receive(:system) { |cmd| commands << cmd; fake_status(22) }
    expect { download_cli('5.0.1.3006') }
      .to raise_error(SystemExit) { |e| expect(e.status).to eq(22) }
    expect(commands.size).to eq(1)
    expect(commands.first).to start_with('curl -L ')
  end
end

# ─────────────────────────────────────────────────────────────────────────────

RSpec.describe 'ENV validation' do
  let(:tmpdir) { Dir.mktmpdir('sonar_env_test') }
  let(:repo)   { File.join(tmpdir, 'repo') }
  let(:temp)   { File.join(tmpdir, 'temp') }
  let(:properties) { File.join(repo, 'sonar-project.properties') }
  let(:scanner_calls) { read_calls(tmpdir).grep(/^sonar-scanner /) }

  after { FileUtils.rm_rf(tmpdir) }

  # Required variables (read through env_has_key): missing or empty must fail.
  %w[AC_REPOSITORY_DIR AC_TEMP_DIR].each do |key|
    context "#{key} is missing" do
      it 'exits non-zero with a Missing message' do
        _out, err, status = run_main(tmpdir, key => nil)
        expect(status.exitstatus).not_to eq(0)
        expect(err).to include("Missing #{key}.")
        expect(scanner_calls).to be_empty
      end
    end

    context "#{key} is empty string" do
      it 'exits non-zero with a Missing message' do
        _out, err, status = run_main(tmpdir, key => '')
        expect(status.exitstatus).not_to eq(0)
        expect(err).to include("Missing #{key}.")
        expect(scanner_calls).to be_empty
      end
    end
  end

  # The variables below are optional by design (see component.yaml), so a
  # missing or empty value must NOT fail the step. These tests pin the
  # current behavior.

  context 'AC_SONAR_PARAMETERS is missing' do
    it "uses the project's own sonar-project.properties" do
      out, err, status = run_main(tmpdir, 'AC_SONAR_VERSION' => '5.0.1.3006')
      expect(status.exitstatus).to eq(0), err
      expect(out).to include("No project parameters found. Using project's sonar-project.properties")
      expect(File.exist?(properties)).to be(false)
    end
  end

  context 'AC_SONAR_PARAMETERS is empty string' do
    it 'exits 0 and creates an empty sonar-project.properties' do
      out, err, status = run_main(tmpdir, 'AC_SONAR_VERSION' => '5.0.1.3006', 'AC_SONAR_PARAMETERS' => '')
      expect(status.exitstatus).to eq(0), err
      expect(out).to include('Creating sonar-project.properties')
      expect(File.read(properties)).to eq('')
    end
  end

  context 'AC_SONAR_PARAMETERS is set' do
    it 'creates sonar-project.properties when it does not exist' do
      out, err, status = run_main(tmpdir, 'AC_SONAR_VERSION' => '5.0.1.3006',
                                          'AC_SONAR_PARAMETERS' => "sonar.projectKey=demo\nsonar.sources=.")
      expect(status.exitstatus).to eq(0), err
      expect(out).to include('Creating sonar-project.properties')
      expect(File.read(properties)).to eq("sonar.projectKey=demo\nsonar.sources=.")
    end

    it 'appends to an existing sonar-project.properties' do
      FileUtils.mkdir_p(repo)
      File.write(properties, "sonar.sources=src\n")
      out, err, status = run_main(tmpdir, 'AC_SONAR_VERSION' => '5.0.1.3006',
                                          'AC_SONAR_PARAMETERS' => 'sonar.projectKey=demo')
      expect(status.exitstatus).to eq(0), err
      expect(out).to include('sonar-project.properties exists appending to it')
      expect(File.read(properties)).to eq("sonar.sources=src\nsonar.projectKey=demo\n")
    end
  end

  context 'AC_SONAR_EXTRA_PARAMETERS is missing' do
    it 'runs sonar-scanner without extra arguments in the repository dir' do
      _out, err, status = run_main(tmpdir, 'AC_SONAR_VERSION' => '5.0.1.3006')
      expect(status.exitstatus).to eq(0), err
      expect(scanner_calls).to eq(["sonar-scanner  (cwd=#{File.realpath(repo)})"])
    end
  end

  context 'AC_SONAR_EXTRA_PARAMETERS is empty string' do
    it 'runs sonar-scanner without extra arguments' do
      out, err, status = run_main(tmpdir, 'AC_SONAR_VERSION' => '5.0.1.3006', 'AC_SONAR_EXTRA_PARAMETERS' => '')
      expect(status.exitstatus).to eq(0), err
      expect(out).to include("@@[command] #{temp}/sonar-scanner-5.0.1.3006/bin/sonar-scanner\n")
      expect(scanner_calls).to eq(["sonar-scanner  (cwd=#{File.realpath(repo)})"])
    end
  end

  context 'AC_SONAR_EXTRA_PARAMETERS is set' do
    it 'appends the extra parameters to the sonar-scanner command' do
      out, err, status = run_main(tmpdir, 'AC_SONAR_VERSION' => '5.0.1.3006', 'AC_SONAR_EXTRA_PARAMETERS' => '-X')
      expect(status.exitstatus).to eq(0), err
      expect(out).to include("@@[command] #{temp}/sonar-scanner-5.0.1.3006/bin/sonar-scanner -X")
      expect(scanner_calls).to eq(["sonar-scanner -X (cwd=#{File.realpath(repo)})"])
    end
  end

  context 'AC_SONAR_VERSION is missing' do
    it 'resolves the latest version from GitHub and downloads it' do
      out, err, status = run_main(tmpdir)
      expect(status.exitstatus).to eq(0), err
      expect(out).to include('Getting latest SonarQube CLI version number...')
      expect(out).to include("Downloading SonarQube CLI version #{FAKE_TAG}...")
      expect(read_calls(tmpdir)).to include(
        'curl -s https://api.github.com/repos/SonarSource/sonar-scanner-cli/releases/latest'
      )
      expect(scanner_calls.size).to eq(1)
    end
  end

  context 'AC_SONAR_VERSION is empty string' do
    it 'skips the latest lookup and uses the empty value as the version' do
      out, err, status = run_main(tmpdir, 'AC_SONAR_VERSION' => '')
      expect(status.exitstatus).to eq(0), err
      expect(out).not_to include('Getting latest SonarQube CLI version number...')
      expect(read_calls(tmpdir).grep(/api\.github\.com/)).to be_empty
      expect(read_calls(tmpdir)).to include(a_string_ending_with("sonar-scanner-cli-.zip -o #{temp}/sonar-scanner-cli-.zip"))
    end
  end

  context "AC_SONAR_VERSION is 'latest'" do
    it 'resolves the latest version from GitHub' do
      out, err, status = run_main(tmpdir, 'AC_SONAR_VERSION' => 'latest')
      expect(status.exitstatus).to eq(0), err
      expect(out).to include("Downloading SonarQube CLI version #{FAKE_TAG}...")
    end
  end

  context 'AC_SONAR_VERSION is a specific version' do
    it 'downloads that version without querying GitHub' do
      out, err, status = run_main(tmpdir, 'AC_SONAR_VERSION' => '5.0.1.3006')
      expect(status.exitstatus).to eq(0), err
      expect(out).to include('Downloading SonarQube CLI version 5.0.1.3006...')
      expect(read_calls(tmpdir).grep(/api\.github\.com/)).to be_empty
    end
  end

  context 'the scanner download fails' do
    it 'exits with the failing command status and does not run the scanner' do
      _out, _err, status = run_main(tmpdir, 'AC_SONAR_VERSION' => '5.0.1.3006') do |bin|
        File.write(File.join(bin, 'curl'), "#!/bin/sh\nexit 22\n")
      end
      expect(status.exitstatus).to eq(22)
      expect(scanner_calls).to be_empty
    end
  end
end


# ─── Coverage Report ──────────────────────────────────────────────────────────
def print_coverage_report
  return unless defined?(Coverage) && Coverage.running?

  result = begin
    Coverage.result(stop: false, clear: false)
  rescue ArgumentError
    Coverage.result
  end

  main_path = result.keys.find { |p| p&.end_with?('main.rb') }
  return puts("\nCoverage: main.rb not found in results") unless main_path

  data      = result[main_path]
  lines     = data.each_with_index.reject { |c, _| c.nil? }
  total     = lines.size
  covered   = lines.count { |c, _| c.to_i > 0 }
  pct       = total.positive? ? (covered * 100.0 / total).round(1) : 100.0
  uncovered = lines.select { |c, _| c.to_i == 0 }.map { |_, i| i + 1 }

  color = pct == 100 ? "\e[32;1m" : pct >= 80 ? "\e[33m" : "\e[31m"
  bar_filled = (pct / 5).round
  bar = "\e[32m" + '█' * bar_filled + "\e[90m" + '░' * (20 - bar_filled) + "\e[0m"

  puts "\n\e[90m#{'═' * 72}\e[0m"
  puts '  Coverage Report'
  puts "\e[90m#{'─' * 72}\e[0m"
  puts "  main.rb  #{bar}  #{color}#{pct}%\e[0m  (#{covered}/#{total} lines)"
  if uncovered.any? && uncovered.size <= 20
    puts "  Uncovered lines: \e[90m#{uncovered.join(', ')}\e[0m"
  elsif uncovered.any?
    puts "  Uncovered lines: \e[90m#{uncovered.first(15).join(', ')} … (+#{uncovered.size - 15} more)\e[0m"
  end
  puts "\e[90m#{'═' * 72}\e[0m"
end

# ─── Runner ───────────────────────────────────────────────────────────────────
if __FILE__ == $PROGRAM_NAME
  RSpec.configure do |config|
    config.add_formatter ReadableFormatter
    config.color        = true
    config.order        = :defined
  end

  exit_code = RSpec::Core::Runner.run(['--order', 'defined'])
  print_coverage_report
  exit exit_code
end
