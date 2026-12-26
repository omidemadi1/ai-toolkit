# Secret Helper (any stack)

The helper is the only code that reads secrets. It follows one contract:

- If `<NAME>_FILE` is set, open that path and return its contents with trailing newlines removed. Spaces are kept, because a password may contain them.
- If `<NAME>_FILE` is set but the file cannot be read, stop with an error that names the path. Never print the value.
- If `<NAME>_FILE` is unset, stop with an error. Pass an explicit default only for non-sensitive settings.
- Never read a raw `<NAME>` variable. A secret must never arrive through `environment:`.

## Node.js

```js
const fs = require('fs');

function readSecret(name) {
  const path = process.env[`${name}_FILE`];
  if (!path) throw new Error(`Missing ${name}_FILE`);
  return fs.readFileSync(path, 'utf8').replace(/[\r\n]+$/, '');
}

const dbPassword = readSecret('DB_PASSWORD');
```

## Python

```python
import os

def read_secret(name, default=None):
    """Read a secret from the file named by NAME_FILE.
    Pass `default` only for non-sensitive settings."""
    path = os.environ.get(f"{name}_FILE")
    if path:
        with open(path, encoding="utf-8") as f:
            return f.read().rstrip("\r\n")
    if default is not None:
        return default
    raise RuntimeError(f"Missing {name}_FILE")

db_password = read_secret("DB_PASSWORD")
```

## Go

```go
package config

import (
	"fmt"
	"os"
	"strings"
)

func ReadSecret(name string) (string, error) {
	path := os.Getenv(name + "_FILE")
	if path == "" {
		return "", fmt.Errorf("missing %s_FILE", name)
	}
	b, err := os.ReadFile(path)
	if err != nil {
		return "", fmt.Errorf("reading %s: %w", path, err)
	}
	return strings.TrimRight(string(b), "\r\n"), nil
}
```

## Shell (entrypoints and scripts)

```sh
if [ -z "${DB_PASSWORD_FILE:-}" ]; then
  echo "Missing DB_PASSWORD_FILE" >&2
  exit 1
fi
# $(...) strips trailing newlines
DB_PASSWORD="$(cat "$DB_PASSWORD_FILE")"
export DB_PASSWORD   # process memory only; never write it into compose or .env
```

## Libraries that only accept environment variables

Read the file once at startup, in the config module or the entrypoint, and pass the value to the library in memory. The compose file still only names the file. Do not write the value into `environment:`, `.env`, or the image.
