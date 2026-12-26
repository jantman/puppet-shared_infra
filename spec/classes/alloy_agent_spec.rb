require 'spec_helper'

describe 'shared_infra::alloy_agent' do
  let(:params) { { 'loki_url' => 'http://loki.example.com:3100/loki/api/v1/push' } }

  def facts_for(hardware, architecture)
    {
      'os'            => { 'architecture' => architecture, 'hardware' => hardware,
                           'family' => 'Debian', 'name' => 'Debian',
                           'release' => { 'major' => '13', 'full' => '13.0' },
                           'distro' => { 'codename' => 'trixie', 'id' => 'Debian' } },
      'networking'    => { 'hostname' => 'testhost', 'ip' => '10.0.0.1' },
      'facterversion' => '4.5.0',
      'kernelrelease' => '6.1.0',
    }
  end

  shared_examples 'a promtail hand-over' do |storage, service|
    it do
      is_expected.to contain_exec('alloy-promtail-handover').
        with_command("/usr/local/bin/alloy-promtail-handover /opt/promtail/positions.yaml #{storage}").
        with_onlyif('/usr/bin/test -s /opt/promtail/positions.yaml').
        with_creates("#{storage}/promtail-positions.yaml").
        that_requires('Class[shared_infra::promtail_absent]').
        that_comes_before(service)
    end
    it { is_expected.to contain_file('/opt/promtail').with_ensure('absent').with_force(true).that_requires(service) }
    it { is_expected.to contain_file('/usr/local/bin/alloy-promtail-handover').with_source('puppet:///modules/shared_infra/alloy_agent/promtail-handover.sh') }
  end

  [['aarch64', 'aarch64', 'arm64'], ['x86_64', 'amd64', 'amd64']].each do |hardware, architecture, arch|
    context "binary on #{hardware}" do
      let(:facts) { facts_for(hardware, architecture) }
      let(:pre_condition) { 'include shared_infra::base' }

      it { is_expected.to compile.with_all_deps }
      it { is_expected.to contain_package('unzip') }
      it do
        is_expected.to contain_archive("/opt/alloy/alloy-1.23.0-linux-#{arch}.zip").
          with_extract_path('/opt/alloy/v1.23.0').
          with_creates("/opt/alloy/v1.23.0/alloy-linux-#{arch}").
          with_checksum_type('sha256').
          with_temp_dir('/opt/alloy')
      end
      it { is_expected.to contain_file('/usr/local/bin/alloy').with_ensure('link').with_target("/opt/alloy/v1.23.0/alloy-linux-#{arch}") }
      # A failed download must leave Promtail running, not the host with no shipper.
      it { is_expected.to contain_file('/usr/local/bin/alloy').that_comes_before('Class[shared_infra::promtail_absent]') }
      # ...and so must a config Alloy rejects.
      it do
        is_expected.to contain_file('/etc/alloy/config.alloy').
          with_validate_cmd('/usr/local/bin/alloy validate %').
          that_requires('File[/usr/local/bin/alloy]').
          that_comes_before('Class[shared_infra::promtail_absent]')
      end
      it { is_expected.to contain_file('/etc/systemd/system/alloy.service').with_source('puppet:///modules/shared_infra/alloy_agent/alloy.service') }
      it { is_expected.to contain_service('alloy').with_ensure('running').with_enable(true) }
      it { is_expected.not_to contain_docker__run('alloy-agent') }
      it { is_expected.not_to contain_firewall('446 alloy-agent tcp 12345') }
      it { is_expected.to contain_class('shared_infra::promtail_absent').with_docker(false).with_manage_firewall(false) }
      it { is_expected.to contain_service('promtail').with_ensure('stopped').with_enable(false) }
      it_behaves_like 'a promtail hand-over', '/var/lib/alloy/data', 'Service[alloy]'
    end
  end

  context 'the unit file' do
    it 'runs as root with reporting off' do
      unit = File.read(File.expand_path('../../files/alloy_agent/alloy.service', __dir__))
      expect(unit).to match(%r{^User=root$})
      expect(unit).to include('--disable-reporting')
      expect(unit).to include('--storage.path=/var/lib/alloy/data')
    end
  end

  context 'binary on an unsupported architecture' do
    let(:facts) { facts_for('armv7l', 'armhf') }
    let(:pre_condition) { 'include shared_infra::base' }

    it { is_expected.to compile.and_raise_error(%r{no Alloy build for armv7l}) }
  end

  context 'binary with firewall' do
    let(:facts) { facts_for('aarch64', 'aarch64') }
    # A caller's Firewall default, like a site.pp ordering rules after its pre chain. An
    # explicit require on the rule would replace it rather than add to it.
    let(:pre_condition) { "include shared_infra::base\nFirewall { require => Class['shared_infra::base'] }" }
    let(:params) { super().merge('manage_firewall' => true, 'firewall_source' => '10.0.0.5') }

    it { is_expected.to compile.with_all_deps }
    it do
      is_expected.to contain_firewall('446 alloy-agent tcp 12345').
        with_dport('12345').with_source('10.0.0.5').that_requires('Service[alloy]')
    end
    it { is_expected.to contain_firewall('446 alloy-agent tcp 12345').that_requires('Class[shared_infra::base]') }
  end

  context 'default config' do
    let(:facts) { facts_for('aarch64', 'aarch64') }
    let(:pre_condition) { 'include shared_infra::base' }

    it do
      is_expected.to contain_file('/etc/alloy/config.alloy').
        with_content(%r{url = "http://loki\.example\.com:3100/loki/api/v1/push"}).
        with_content(%r{"__path__" = "/var/log/\*\*/\*\.log",\n\s+"job"\s+= "varlog",\n\s+"host"\s+= "testhost"}).
        with_content(%r{loki\.source\.journal "journal" \{}).
        with_content(%r{job  = "systemd-journal",\n\s+host = "testhost"}).
        with_content(%r{source_labels = \["__journal__systemd_unit"\]\n\s+target_label  = "unit"}).
        with_content(%r{source_labels = \["__journal__hostname"\]\n\s+target_label  = "nodename"}).
        with_content(%r{source_labels = \["__journal_syslog_identifier"\]\n\s+target_label  = "syslog_identifier"}).
        with_content(%r{legacy_positions_file = "/var/lib/alloy/data/promtail-positions\.yaml"}).
        without_content(%r{legacy_position \{}).
        without_content(%r{additional_config, from the caller})
    end
  end

  context 'journal only, with additional_config' do
    let(:facts) { facts_for('aarch64', 'aarch64') }
    let(:pre_condition) { 'include shared_infra::base' }
    let(:params) do
      super().merge('scrape_varlog' => false, 'additional_config' => "loki.source.file \"extra\" {\n}\n")
    end

    it do
      is_expected.to contain_file('/etc/alloy/config.alloy').
        with_content(%r{loki\.source\.journal "journal"}).
        without_content(%r{varlog}).
        with_content(%r{^loki\.source\.file "extra" \{$})
    end
  end

  context 'varlog only' do
    let(:facts) { facts_for('aarch64', 'aarch64') }
    let(:pre_condition) { 'include shared_infra::base' }
    let(:params) { super().merge('scrape_journald' => false) }

    it { is_expected.to contain_file('/etc/alloy/config.alloy').with_content(%r{"job"\s+= "varlog"}).without_content(%r{loki\.source\.journal}) }
  end

  context 'Docker' do
    let(:facts) { facts_for('x86_64', 'amd64') }
    let(:pre_condition) { "include shared_infra::base\ninclude docker" }
    let(:params) do
      super().merge(
        'use_docker'        => true,
        'docker_net'        => 'monitoring',
        'additional_mounts' => ['/opt/unifi8/logs:/opt/unifi/logs:ro'],
        'promtail_firewall' => true,
      )
    end

    it { is_expected.to compile.with_all_deps }
    it do
      is_expected.to contain_docker__run('alloy-agent').
        with_image('grafana/alloy:v1.23.0').
        with_net('monitoring').
        with_ports([]).
        with_volumes([
          '/opt/alloy-agent/config.alloy:/etc/alloy/config.alloy:ro',
          '/opt/alloy-agent/data:/var/lib/alloy/data',
          '/var/log:/var/log:ro',
          '/run/log:/run/log:ro',
          '/etc/machine-id:/etc/machine-id:ro',
          '/opt/unifi8/logs:/opt/unifi/logs:ro',
        ]).
        with_command(%r{^run /etc/alloy/config\.alloy --storage\.path=/var/lib/alloy/data --server\.http\.listen-addr=0\.0\.0\.0:12345 --disable-reporting$})
    end
    it { is_expected.to contain_file('/opt/alloy-agent/config.alloy').that_notifies('Service[docker-alloy-agent]') }
    it { is_expected.to contain_file('/usr/local/bin/docker-run-alloy-agent-start.sh').that_comes_before('Class[shared_infra::promtail_absent]') }
    it { is_expected.not_to contain_service('alloy') }
    it { is_expected.not_to contain_archive('/opt/alloy/alloy-1.23.0-linux-amd64.zip') }
    it { is_expected.to contain_docker__run('promtail').with_ensure('absent') }
    it { is_expected.to contain_firewall('800 promtail http metrics tcp 9080').with_ensure('absent') }
    it_behaves_like 'a promtail hand-over', '/opt/alloy-agent/data', 'Service[docker-alloy-agent]'
  end

  context 'binary replacing a Promtail container' do
    let(:facts) { facts_for('x86_64', 'amd64') }
    let(:pre_condition) { "include shared_infra::base\ninclude docker" }
    let(:params) { super().merge('promtail_docker' => true) }

    it { is_expected.to compile.with_all_deps }
    it { is_expected.to contain_service('alloy') }
    it { is_expected.to contain_docker__run('promtail').with_ensure('absent') }
    it { is_expected.not_to contain_service('promtail') }
    it { is_expected.to contain_file('/usr/local/bin/alloy').that_comes_before('Class[shared_infra::promtail_absent]') }
  end
end
