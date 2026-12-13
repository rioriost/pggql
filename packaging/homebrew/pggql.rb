# SPDX-License-Identifier: MIT
# Homebrew Formula for pggql (PostgreSQL 18 Native ISO GQL Graph Database Engine)
#
# Usage (from local checkout or tap):
#   brew install --build-from-source ./packaging/homebrew/pggql.rb

class Pggql < Formula
  desc "Native ISO/IEC 39075:2024 (GQL) Graph Database Engine for PostgreSQL"
  homepage "https://github.com/rioriost/pggql"
  url "https://github.com/rioriost/pggql/archive/refs/tags/pggql-1.0.0-rc3.tar.gz"
  version "1.0.0-rc3"
  license "MIT"
  head "https://github.com/rioriost/pggql.git", branch: "main"

  depends_on "icu4c"
  depends_on "postgresql@18"

  def postgresql
    Formula["postgresql@18"]
  end

  def install
    pg_config = postgresql.opt_bin/"pg_config"
    system "make", "-f", "Makefile.pgxs", "PG_CONFIG=#{pg_config}"

    mkdir_p lib/postgresql.name
    mkdir_p share/postgresql.name/"extension"

    install_args = [
      "PG_CONFIG=#{pg_config}",
      "pkglibdir=#{lib/postgresql.name}",
      "datadir=#{share/postgresql.name}",
    ]
    system "make", "-f", "Makefile.pgxs", "install", *install_args
  end

  def caveats
    <<~EOS
      To enable pggql in PostgreSQL 18, run in psql:
        CREATE EXTENSION pg_gql;
    EOS
  end

  test do
    pg_ctl = postgresql.opt_bin/"pg_ctl"
    psql = postgresql.opt_bin/"psql"
    port = free_port

    datadir = testpath/"data"
    system pg_ctl, "initdb", "-D", datadir
    system pg_ctl, "start", "-D", datadir, "-l", testpath/"log", "-o", "-p #{port}"
    begin
      output = shell_output("#{psql} -p #{port} -Atqc \"CREATE EXTENSION pg_gql; SELECT gql.version();\" postgres")
      assert_match "1.0.0", output
    ensure
      system pg_ctl, "stop", "-D", datadir
    end
  end
end
