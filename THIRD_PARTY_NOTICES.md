# Third-party notices

ChillIt IDE is proprietary software (see `LICENSE`). It includes, or downloads at your request, the
third-party components below, each under its own license. Nothing in ChillIt IDE's license limits
the rights these licenses give you.

The bundled language servers and debuggers are shipped as published by their authors, in the
`ChillItTools` folder (`ChillIt.app/Contents/Resources/ChillItTools` on macOS). Their license
files are kept inside each tool's folder.

## Bundled with every build

| Component | Version | License | Source |
| --- | --- | --- | --- |
| IBM Plex Sans, IBM Plex Mono | — | SIL Open Font License 1.1 | https://github.com/IBM/plex |
| Roboto (AlloyUI interface font) | — | Apache License 2.0 / SIL Open Font License 1.1 | https://github.com/googlefonts/roboto |
| Node.js | 26.15.0 | MIT and the licenses in its `LICENSE` file | https://nodejs.org |
| npm | bundled with Node.js | Artistic License 2.0 | https://github.com/npm/cli |
| Eclipse Temurin JRE | 25.0.5+8, 21.0.13.1+2 | GPL 2.0 with the Classpath Exception | https://adoptium.net |
| clangd | 23.1.0 | Apache License 2.0 with LLVM Exceptions | https://github.com/clangd/clangd |
| netcoredbg | 3.2.0-1092 | MIT | https://github.com/Samsung/netcoredbg |
| vscode-js-debug | 1.140.1 | MIT | https://github.com/microsoft/vscode-js-debug |
| Pyright | 1.1.414 | MIT | https://github.com/microsoft/pyright |
| Eclipse JDT Language Server | 1.64.0 | Eclipse Public License 2.0 | https://github.com/eclipse-jdtls/eclipse.jdt.ls |
| Java Debug Server | 0.53.1 | Eclipse Public License 1.0 | https://github.com/microsoft/java-debug |
| Kotlin Language Server | 1.3.13 | MIT | https://github.com/fwcd/kotlin-language-server |
| Kotlin Debug Adapter | 0.4.4 | MIT | https://github.com/fwcd/kotlin-debug-adapter |
| debugpy | 1.8.22 | MIT | https://github.com/microsoft/debugpy |
| csharp-ls | 0.28.0 | MIT | https://github.com/razzmatazz/csharp-language-server |
| TypeScript | 5.9.3 | Apache License 2.0 | https://github.com/microsoft/TypeScript |
| typescript-language-server | 6.1.0 | Apache License 2.0 | https://github.com/typescript-language-server/typescript-language-server |
| vscode-langservers-extracted | 4.10.0 | MIT | https://github.com/hrsh7th/vscode-langservers-extracted |
| @tailwindcss/language-server | 0.16.0 | MIT | https://github.com/tailwindlabs/tailwindcss-intellisense |

The npm packages above bring their own dependencies, each with its license file in
`ChillItTools/web/node_modules`.

## Windows builds

| Component | License | Source |
| --- | --- | --- |
| Swift runtime and Foundation | Apache License 2.0 with Runtime Library Exception | https://swift.org |
| ICU | Unicode License v3 | https://icu.unicode.org |
| Microsoft Visual C++ runtime | Microsoft Visual C++ Redistributable license | https://learn.microsoft.com/cpp/windows/latest-supported-vc-redist |

## Linux builds

The Swift runtime is linked into the executable (Apache License 2.0 with Runtime Library
Exception, https://swift.org). The `lib` folder holds these libraries from Ubuntu 22.04, unchanged:

| Component | License | Source |
| --- | --- | --- |
| SDL 3 | zlib License | https://libsdl.org |
| SQLite | Public domain | https://sqlite.org |
| libcurl | curl License (MIT-style) | https://curl.se |
| GnuTLS | LGPL 2.1 or later | https://gnutls.org |
| Nettle, Hogweed | LGPL 3 or later / GPL 2 or later | https://www.lysator.liu.se/~nisse/nettle/ |
| GMP | LGPL 3 or later / GPL 2 or later | https://gmplib.org |
| libtasn1 | LGPL 2.1 or later | https://www.gnu.org/software/libtasn1/ |
| p11-kit | BSD 3-Clause | https://p11-glue.github.io/p11-glue/p11-kit.html |
| libidn2, libunistring | LGPL 3 or later / GPL 2 or later | https://www.gnu.org/software/libidn/ |
| OpenSSL | Apache License 2.0 | https://openssl.org |
| libssh | LGPL 2.1 | https://www.libssh.org |
| librtmp | LGPL 2.1 | https://rtmpdump.mplayerhq.hu |
| nghttp2 | MIT | https://nghttp2.org |
| libpsl | MIT | https://github.com/rockdaboot/libpsl |
| MIT Kerberos (krb5, gssapi, k5crypto, com_err) | MIT Kerberos License | https://web.mit.edu/kerberos/ |
| keyutils | LGPL 2.1 or later | https://people.redhat.com/~dhowells/keyutils/ |
| OpenLDAP (libldap, liblber) | OpenLDAP Public License 2.8 | https://www.openldap.org |
| Cyrus SASL | BSD-style (CMU) | https://www.cyrusimap.org/sasl/ |
| libffi | MIT | https://sourceware.org/libffi/ |
| libxml2 | MIT | https://gitlab.gnome.org/GNOME/libxml2 |
| ICU | Unicode License v3 | https://icu.unicode.org |
| zstd | BSD 3-Clause | https://github.com/facebook/zstd |
| Brotli | MIT | https://github.com/google/brotli |
| XZ Utils (liblzma) | Public domain / 0BSD | https://tukaani.org/xz/ |

The LGPL libraries are linked dynamically and kept as separate files: you may replace them with
your own builds. Their source code is available from the projects above and from Ubuntu
(https://packages.ubuntu.com, release 22.04 "jammy").

On Linux, ChillIt IDE also loads FFmpeg's libavcodec from your system, if installed, to show an
Android device's screen. FFmpeg is not bundled.

## Downloaded at your request

The Database tool window downloads these JDBC drivers from Maven Central only when you choose to:

| Component | Version | License | Source |
| --- | --- | --- | --- |
| PostgreSQL JDBC Driver | 42.7.15 | BSD 2-Clause | https://jdbc.postgresql.org |
| Microsoft JDBC Driver for SQL Server | 13.4.0 | MIT | https://github.com/microsoft/mssql-jdbc |
| MariaDB Connector/J | 3.5.7 | LGPL 2.1 | https://mariadb.com/kb/en/about-mariadb-connector-j/ |
