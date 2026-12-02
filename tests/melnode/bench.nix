# Throughput benchmark for melnode: two of the melnode test's nodes, a and b, on one link, with the
# kernel module taken from kmodSrc. Not a check: it needs host taps and KVM, so build its driver
# and run that as root on the host.
#
#   ip link add mvb0 mtu 9000 type bridge && ip link set mvb0 up
#   for t in mvb-a mvb-b; do ip tuntap add mode tap name $t && ip link set $t mtu 9000 master mvb0 up; done
#   MVB_OUT=results.json ./result/bin/nixos-test-driver
#
# With cpuMax (a cgroup v2 cpu.max value, e.g. "54000 100000" for an Oracle E2.1.Micro), each VM's
# qemu runs in a cgroup capped at that, so run the driver in a delegated scope:
#
#   systemd-run --scope -p Delegate=yes ./result/bin/nixos-test-driver
{
  inputs,
  pkgs,
  lib,
  melinoeLib,
  kmodSrc,
  cpus ? {
    a = "2-5,22-25";
    b = "6-9,26-29";
  },
  hostNode ? 0,
  cores ? 8,
  memoryMiB ? 8192,
  reps ? 5,
  seconds ? 30,
  inlineCrypto ? false,
  cpuMax ? null,
}:
let
  inherit (import ./nodes.nix { inherit lib; }) nodes node;
  benched = lib.filterAttrs (name: _: name == "a" || name == "b") nodes;
in
pkgs.testers.runNixOSTest {
  name = "melnode-bench";

  node.pkgsReadOnly = false;
  node.specialArgs = {
    inputs = inputs // {
      melinoe-vpn-kmod = kmodSrc;
    };
    inherit melinoeLib;
  };
  nodes = lib.mapAttrs (name: v: {
    imports = [ (node name) ];
    melinoe.melnode.peers = lib.mkForce (lib.genAttrs (lib.remove "c" v.peers) (_: 0));
    melinoe.uplinks = lib.mkForce [
      {
        interfaces = [ "eth1" ];
        address = "192.168.1.${toString v.id}/24";
        mtu = 9000;
      }
    ];
    melinoe.melnode.inlineCrypto = inlineCrypto;
    melinoe.firewall.openPorts.tcp = [ 5201 ];
    environment.systemPackages = [ pkgs.iperf3 ];
    boot.kernelParams = [
      "mitigations=off"
      "clocksource=kvm-clock"
    ];

    virtualisation = {
      inherit cores;
      memorySize = memoryMiB;
      vlans = lib.mkForce [ ];
      qemu.options = [
        "-cpu host"
        "-object memory-backend-ram,id=mvbmem,size=${toString memoryMiB}M,host-nodes=${toString hostNode},policy=bind,prealloc=on"
        "-machine memory-backend=mvbmem"
        "-netdev tap,id=mvb,ifname=mvb-${name},script=no,downscript=no,vhost=on"
        "-device virtio-net-pci,netdev=mvb,mac=52:54:00:4d:56:0${toString v.id}"
      ];
    };
  }) benched;

  testScript = ''
    import json, os, subprocess, time

    cpus = ${builtins.toJSON cpus}
    cpu_max = ${if cpuMax == null then "None" else builtins.toJSON cpuMax}
    vms = {"a": a, "b": b}

    def tree(pid):
        pids = [pid]
        for task in os.listdir(f"/proc/{pid}/task"):
            with open(f"/proc/{pid}/task/{task}/children") as fh:
                for child in fh.read().split():
                    pids += tree(int(child))
        return pids

    def pin():
        for name, m in vms.items():
            assert m.process is not None
            for pid in tree(m.process.pid):
                subprocess.run(["taskset", "-a", "-cp", cpus[name], str(pid)], check=True,
                               stdout=subprocess.DEVNULL)

    def stat(m):
        cpu = [int(x) for x in m.succeed("head -1 /proc/stat").split()[1:]]
        mel = m.succeed("cat /sys/class/net/mel0/statistics/tx_bytes /sys/class/net/mel0/statistics/rx_bytes").split()
        return cpu, int(mel[0]) + int(mel[1])

    def busy(before, after, secs):
        d = [y - x for x, y in zip(before, after)]
        return (sum(d) - d[3] - d[4]) / os.sysconf("SC_CLK_TCK") / secs

    def iperf(client, server_ip, reverse):
        before = {n: stat(m) for n, m in vms.items()}
        t0 = time.monotonic()
        out = client.succeed(f"iperf3 -c {server_ip} -t ${toString seconds} -O 3 -J {'-R' if reverse else '''}")
        secs = time.monotonic() - t0
        after = {n: stat(m) for n, m in vms.items()}
        r = json.loads(out)
        end = r["end"]
        return {
            "route": client.execute(f"ip route get {server_ip.split('%')[0]}" + (" dev eth1" if "%" in server_ip else ""))[1].strip(),
            "mel0_gbytes": {n: (after[n][1] - before[n][1]) / 1e9 for n in vms},
            "cores_busy": {n: busy(before[n][0], after[n][0], secs) for n in vms},
            "gbps": end["sum_received"]["bits_per_second"] / 1e9,
            "retransmits": end["sum_sent"].get("retransmits"),
            "cpu_sender": end["cpu_utilization_percent"]["remote_total" if reverse else "host_total"],
            "cpu_receiver": end["cpu_utilization_percent"]["host_total" if reverse else "remote_total"],
        }

    cgroot = None
    if cpu_max is not None:
        with open("/proc/self/cgroup") as fh:
            cgroot = "/sys/fs/cgroup" + fh.read().strip().split("::")[-1]
        os.makedirs(cgroot + "/driver", exist_ok=True)
        with open(cgroot + "/cgroup.procs") as fh:
            procs = fh.read().split()
        for pid in procs:
            with open(cgroot + "/driver/cgroup.procs", "w") as fh:
                fh.write(pid)
        with open(cgroot + "/cgroup.subtree_control", "w") as fh:
            fh.write("+cpu")
        for name in vms:
            os.makedirs(f"{cgroot}/vm-{name}", exist_ok=True)
            with open(f"{cgroot}/vm-{name}/cpu.max", "w") as fh:
                fh.write(cpu_max)

    def cap():
        if cgroot is None:
            return
        for name, m in vms.items():
            assert m.process is not None
            for pid in tree(m.process.pid):
                with open(f"{cgroot}/vm-{name}/cgroup.procs", "w") as fh:
                    fh.write(str(pid))

    start_all()
    cap()
    pin()
    for m in vms.values():
        m.wait_for_unit("melnode-cp.service")
    a.succeed("ip -o addr show eth1 | grep -q 192.168.1.1/")
    b.succeed("ip -o addr show eth1 | grep -q 192.168.1.2/")
    b.wait_until_succeeds("ping -c1 -W1 198.18.0.1", timeout=120)
    a.wait_until_succeeds("ping -c1 -W1 198.18.0.2", timeout=120)
    pin()

    info = {
        "kernel": a.succeed("uname -r").strip(),
        "mel0_mtu": a.succeed("cat /sys/class/net/mel0/mtu").strip(),
        "eth1_mtu": a.succeed("cat /sys/class/net/eth1/mtu").strip(),
        "inline_crypto": a.succeed("cat /sys/module/melinoe_vpn/parameters/inline_crypto").strip(),
        "cpu_max": cpu_max,
        "clocksource": a.succeed("cat /sys/devices/system/clocksource/clocksource0/current_clocksource").strip(),
    }
    print(info)

    for name, m in vms.items():
        assert m.process is not None
        info[f"pinned_{name}"] = subprocess.run(
            "for p in " + " ".join(map(str, tree(m.process.pid))) + "; do taskset -cp $p; done",
            shell=True, capture_output=True, text=True).stdout
    print(info)
    a.succeed("iperf3 -s -D")
    b.succeed("iperf3 -s -D")
    results = {"info": info, "runs": []}
    a_ll = a.succeed("ip -6 -o addr show dev eth1 scope link | awk '{print $4}' | cut -d/ -f1 | head -1").strip()
    cases = [
        ("underlay b->a", b, f"{a_ll}%eth1", False),
        ("underlay a->b", b, f"{a_ll}%eth1", True),
    ] + [
        ("mel0 b->a", b, "198.18.0.1", False),
        ("mel0 a->b", b, "198.18.0.1", True),
    ] * ${toString reps}
    for label, client, ip, reverse in cases:
        r = iperf(client, ip, reverse)
        r["case"] = label
        print(r)
        results["runs"].append(r)

    with open(os.environ.get("MVB_OUT", "results.json"), "w") as fh:
        json.dump(results, fh, indent=1)
  '';
}
