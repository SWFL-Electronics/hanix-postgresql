# PostgreSQL HaNix application

This repository packages PostgreSQL 17 as a scheduler-managed HaNix app. It
keeps its data in the declared ZFS-backed fleet path, listens only on the
configured private addresses, and accepts remote connections only from the
explicitly allowed client addresses. PostgreSQL is not published through Caddy
or a public route.

The fleet supplies database role password files from SOPS. The app validates
the generated hexadecimal secrets and applies them after PostgreSQL has
created the declared roles. No credentials or database data belong in this
repository.
