require 'spec_helper'

describe 'shared_infra::promtail_absent' do
  let(:facts) do
    {
      'os'            => { 'architecture' => 'aarch64', 'hardware' => 'aarch64', 'family' => 'Debian',
                           'name' => 'Debian', 'release' => { 'major' => '13', 'full' => '13.0' },
                           'distro' => { 'codename' => 'trixie', 'id' => 'Debian' } },
      'networking'    => { 'hostname' => 'testhost', 'ip' => '10.0.0.1' },
      'facterversion' => '4.5.0',
      'kernelrelease' => '6.1.0',
    }
  end
  let(:pre_condition) { 'include shared_infra::base' }

  context 'binary Promtail' do
    it { is_expected.to compile.with_all_deps }
    it { is_expected.to contain_service('promtail').with_ensure('stopped').with_enable(false) }
    ['/etc/systemd/system/promtail.service', '/usr/local/bin/promtail', '/usr/local/bin/promtail-linux-arm64'].each do |f|
      it { is_expected.to contain_file(f).with_ensure('absent').that_requires('Service[promtail]').that_notifies('Exec[systemd-reload]') }
    end
    it { is_expected.not_to contain_docker__run('promtail') }
    it { is_expected.not_to contain_firewall('800 promtail http metrics tcp 9080') }
    # The hand-over reads its positions after this class: the caller removes it.
    it { is_expected.not_to contain_file('/opt/promtail') }
  end

  context 'binary Promtail on a stock Debian arm64 host' do
    let(:facts) { super().merge('os' => super()['os'].merge('architecture' => 'arm64')) }

    it { is_expected.to compile.with_all_deps }
    it { is_expected.to contain_file('/usr/local/bin/promtail-linux-arm64').with_ensure('absent') }
  end

  context 'Promtail container with its firewall rule' do
    let(:pre_condition) { "include shared_infra::base\ninclude docker" }
    let(:params) { { 'docker' => true, 'manage_firewall' => true } }

    it { is_expected.to compile.with_all_deps }
    it { is_expected.to contain_docker__run('promtail').with_ensure('absent') }
    it { is_expected.to contain_firewall('800 promtail http metrics tcp 9080').with_ensure('absent') }
    it { is_expected.not_to contain_service('promtail') }
  end
end
