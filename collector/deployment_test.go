package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

// Exercise the deployment scripts with a temporary home, fake ssh command,
// service manager and executable. No command can contact a host.
func TestDeployment(t *testing.T) {
	root := t.TempDir()
	home := filepath.Join(root, "fixture home")
	if err := os.Mkdir(home, 0700); err != nil {
		t.Fatal(err)
	}
	script := func(name, body string) {
		write(t, root, name, "#!/bin/sh\nset -eu\n"+body+"\n")
		if err := os.Chmod(filepath.Join(root, name), 0700); err != nil {
			t.Fatal(err)
		}
	}
	for _, name := range []string{"setup", "control", "ssh-common"} {
		b, err := os.ReadFile(name)
		if err != nil {
			t.Fatal(err)
		}
		script("collector/"+name, string(b))
	}
	script("collector/build", "exit 0")
	script(".build/pi/bin/blackbox-pi", `case "$1" in
version) echo test ;;
health) echo "fixture healthy" ;;
*) exit 1 ;;
esac`)
	script("mock/ssh", `
for expected in -T -o BatchMode=yes -o StrictHostKeyChecking=yes -o ClearAllForwardings=yes -o ForwardAgent=no -o ConnectTimeout=10 -- bench-pi; do
    [ "$1" = "$expected" ] || exit 2
    shift
done
[ "$#" = 1 ] || exit 2
cd "$HOME"
exec /bin/sh -c "$1"`)
	script("mock/uname", `echo "Linux aarch64"`)
	// The real Pi has GNU mv. Darwin lacks the -T flag.
	script("mock/mv", `[ "$1" = -fT ]
exec /bin/mv -f "$2" "$3"`)
	script("mock/systemctl", `echo "$*" >> "$HOME/service-calls"`)
	run := func(ok bool, name string, args ...string) string {
		t.Helper()
		cmd := exec.Command(filepath.Join(root, "collector", name), args...)
		cmd.Dir = root
		cmd.Env = []string{"HOME=" + home, "PATH=" + filepath.Join(root, "mock") + ":/usr/bin:/bin"}
		out, err := cmd.CombinedOutput()
		if (err == nil) != ok {
			t.Fatalf("%s %v: %v\n%s", name, args, err, out)
		}
		return string(out)
	}
	run(false, "setup", "-oProxyCommand=anything")
	run(false, "setup", "bench-pi", "--service", "--serial", "/dev/ttyACM1;exit 0")
	run(false, "control", "bench-pi", "unknown")
	run(true, "setup", "bench-pi")
	run(true, "setup", "bench-pi", "--service", "--serial", "/dev/ttyACM1", "--baud", "9600")
	service := filepath.Join(home, ".config/systemd/user/blackbox-pi.service")
	unit, err := os.ReadFile(service)
	if err != nil || !strings.Contains(string(unit), "ExecStart=%h/.local/bin/blackbox-pi serve --serial /dev/ttyACM1 --baud 9600\n") {
		t.Fatal(err, string(unit))
	}
	if !strings.Contains(run(true, "control", "bench-pi", "health"), "fixture healthy") {
		t.Fatal("health command failed")
	}
	run(true, "control", "bench-pi", "stop")
	run(true, "control", "bench-pi", "start")
	write(t, home, ".local/state/blackbox-pi/preserve", "keep")
	run(true, "control", "bench-pi", "uninstall")
	for _, path := range []string{service, filepath.Join(home, ".local/bin/blackbox-pi")} {
		if _, err := os.Stat(path); !os.IsNotExist(err) {
			t.Fatal("unexpected file after uninstall", path)
		}
	}
	if _, err := os.Stat(filepath.Join(home, ".local/state/blackbox-pi/preserve")); err != nil {
		t.Fatal("uninstall touched private data", err)
	}
}
