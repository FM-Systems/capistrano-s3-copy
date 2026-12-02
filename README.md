# Capistrano::S3::Copy

A Capistrano 3 SCM plugin. It builds the release from a local git checkout, uploads the tarball to S3, and has
each server pull it from there with the AWS CLI. After a successful deploy it also renders and uploads
`aws_install.sh`, which auto-scaled instances launched later download and run to install the same release.

    s3://<aws_releases_bucket>/<app_env>/<release_timestamp>.tar.gz
    s3://<aws_releases_bucket>/<app_env>/aws_install.sh

The AWS CLI must be installed on the deploying machine and on the servers.

## Installation

    group :development do
      gem 'capistrano-s3-copy', git: 'https://github.com/FM-Systems/capistrano-s3-copy.git', branch: 'capistrano_3', require: false
    end

Capfile:

    require "capistrano/setup"
    require "capistrano/deploy"
    require "capistrano/s3_copy"
    install_plugin Capistrano::S3Copy

## Settings

| Setting | Default | |
|---|---|---|
| `aws_releases_bucket` | required | |
| `app_env` | required | S3 prefix |
| `repo_url`, `branch`, `revision` | | `revision` may be a SHA, tag or branch; defaults to the tip of `branch` |
| `aws_access_key_id`, `aws_secret_access_key` | unset | Passed to the CLI when set; otherwise its own credential chain (instance role, `~/.aws`) is used |
| `aws_region` | unset | Passed as `AWS_DEFAULT_REGION` |
| `copy_dir` | `/tmp/<application>` | Local build directory. Make it unique per app on a shared build box |
| `copy_exclude` | `%w(.git)` | Paths removed from the checkout before packaging (shell globs) |
| `build_script` | unset | Run in the checkout before excludes are removed, e.g. an asset build |
| `copy_remote_dir` | `/tmp` | Where servers download the tarball |
| `git_shallow_clone` | `50` | Clone depth |
| `aws_install_script_path` | `config/aws_install.sh.erb` if present, else the bundled template | |

The install script template gets `configuration[:key]` (any Capistrano setting, plus `releases_path`,
`release_path`, `shared_path` and `current_path`), `filename`, `remote_filename` and `decompress(file)`.
