require "capistrano/scm/plugin"
require "erb"
require "open3"

# Builds the release from a local git checkout, ships it to the servers through S3 with the AWS CLI, and stores a
# rendered aws_install.sh next to it so freshly launched (auto-scaled) instances can install the same release
class Capistrano::S3Copy < Capistrano::SCM::Plugin
  DEFAULT_INSTALL_SCRIPT = File.expand_path("s3_copy/aws_install.sh.erb", __dir__)

  InstallScript = Struct.new(:configuration, :filename, :remote_filename) do
    def decompress(file) = ["tar", "xzf", file]

    def render(template) = ERB.new(template, trim_mode: "<>-").result(binding)
  end

  def set_defaults
    set_if_empty :git_shallow_clone, 50
    set_if_empty :copy_dir, -> { "/tmp/#{fetch(:application)}" }
    set_if_empty :copy_exclude, %w(.git)
    set_if_empty :copy_remote_dir, "/tmp"
    set_if_empty :aws_install_script_path, -> { File.exist?("config/aws_install.sh.erb") ? "config/aws_install.sh.erb" : DEFAULT_INSTALL_SCRIPT }
  end

  def register_hooks
    before "deploy:check", "s3_copy:check"
    before "deploy:set_current_revision", "s3_copy:set_current_revision"
    after "deploy:new_release_path", "s3_copy:create_release"
    after "deploy:finished", "s3_copy:store_aws_install_script"
  end

  def define_tasks
    plugin = self

    namespace :s3_copy do
      task :check do
        raise "Missing aws_releases_bucket setting" if fetch(:aws_releases_bucket).to_s.empty?

        plugin.locally do
          execute :git, "--version"
          execute :aws, "--version"
        end
        on(release_roles(:all)) { execute :aws, "--version" }
      end

      task :set_current_revision do
        set :current_revision, plugin.revision
      end

      task :create_release do
        plugin.build_package
        plugin.upload(plugin.local_package, plugin.s3_key(plugin.package_name))
        package = plugin.local_package
        plugin.locally { execute :rm, "-f", package }
        plugin.distribute
      end

      task :store_aws_install_script do
        path = File.join(fetch(:copy_dir), "aws_install.sh")
        File.write(path, plugin.install_script) unless dry_run?
        plugin.upload(path, plugin.s3_key("aws_install.sh"))
      end
    end
  end

  # run_locally ignores --dry-run
  def locally(&block)
    backend = dry_run? ? SSHKit::Backend::Printer.new(SSHKit::Host.new(:local), &block) : SSHKit::Backend::Local.new(&block)
    backend.run
  end

  def revision
    @revision ||= resolve_revision
  end

  def package_name = "#{fetch(:release_timestamp)}.tar.gz"

  def local_package = File.join(fetch(:copy_dir), package_name)

  def remote_package = File.join(fetch(:copy_remote_dir), package_name)

  def s3_key(name) = "#{fetch(:app_env)}/#{name}"

  def s3_url(key) = "s3://#{fetch(:aws_releases_bucket)}/#{key}"

  def build_package
    copy_dir = fetch(:copy_dir)
    checkout = File.join(copy_dir, fetch(:release_timestamp))
    rev = revision
    build_script = fetch(:build_script)
    excludes = Array(fetch(:copy_exclude)).map { |pattern| File.join(checkout, pattern) }
    package = local_package

    locally do
      execute :mkdir, "-p", copy_dir
      execute :rm, "-rf", checkout, package
      execute :git, :clone, "-q", "--depth", fetch(:git_shallow_clone), "--branch", fetch(:branch), fetch(:repo_url), checkout
      execute :git, "-C", checkout, :checkout, "-q", "-b", "deploy", rev
      execute "cd #{checkout} && #{build_script}" if build_script
      execute :rm, "-rf", *excludes
      execute :echo, rev, ">", File.join(checkout, "REVISION")
      execute :tar, "czf", package, "-C", copy_dir, File.basename(checkout)
      execute :rm, "-rf", checkout
    end
  end

  def upload(path, key)
    url = s3_url(key)
    env = aws_env
    locally do
      with(env) { execute :aws, :s3, :cp, path, url, "--sse", "AES256", "--only-show-errors" }
    end
  end

  def distribute
    url = s3_url(s3_key(package_name))
    package = remote_package
    releases = releases_path
    env = aws_env

    on release_roles(:all) do
      with(env) { execute :aws, :s3, :cp, url, package, "--only-show-errors" }
      execute :mkdir, "-p", releases
      within(releases) { execute :tar, "xzf", package }
      execute :rm, package
    end
  end

  def install_script
    configuration = Hash.new { |_, key| fetch(key) }
    configuration.merge!(releases_path: releases_path.to_s, release_path: release_path.to_s,
                         shared_path: shared_path.to_s, current_path: current_path.to_s)
    InstallScript.new(configuration, local_package, remote_package).render(File.read(fetch(:aws_install_script_path)))
  end

  # Explicit keys when they're set, otherwise the AWS CLI's own credential chain (instance role, ~/.aws)
  def aws_env
    { aws_access_key_id: fetch(:aws_access_key_id), aws_secret_access_key: fetch(:aws_secret_access_key),
      aws_default_region: fetch(:aws_region) }.reject { |_, value| value.to_s.empty? }
  end

  private

  def resolve_revision
    rev = fetch(:revision).to_s
    return rev if rev.match?(/\A\h{40}\z/)

    ref = rev.empty? ? fetch(:branch) : rev
    out, status = Open3.capture2("git", "ls-remote", fetch(:repo_url), ref)
    sha = out.split.first if status.success?
    raise "Couldn't resolve #{ref} in #{fetch(:repo_url)}" if sha.nil?

    sha
  end
end
