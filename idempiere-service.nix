# idempiere-service.nix
# NixOS module for iDempiere systemd service (Phase 2)
#
# IMPORTANT: Only add this AFTER running the Ansible installation playbook!
#
# Workflow:
#   1. Prerequisites installed (idempiere-prerequisites.nix)
#   2. Ansible has installed iDempiere to /opt/idempiere-server
#   3. Add this to configuration.nix:
#      imports = [ ./idempiere-prerequisites.nix ./idempiere-service.nix ];
#   4. Run: sudo nixos-rebuild switch
#
# The service will start automatically after rebuild.

{ config, pkgs, lib, ... }:

let
  idempiere = {
    user = "idempiere";
    group = "idempiere";
    installDir = "/opt/idempiere-server";
  };

  #############################################################################
  # JVM heap sizing
  #
  # The max heap is half of the memory this instance is allowed. It is computed
  # at service start rather than baked in, because the memory limit belongs to
  # the Incus container and can be resized (`incus config set ... limits.memory`)
  # without a rebuild; the next restart picks the new size up.
  #
  # Why the JVM cannot be asked for this itself:
  # -XX:MaxRAMPercentage=50 is wrong inside an Incus container. The JVM cannot
  # resolve the container's cgroup path - /proc/self/cgroup reports "/.lxc" -
  # so it reports "Memory Limit: Unlimited" and sizes the heap from the HOST's
  # RAM: 256 GiB on the Incus host, against a 16 GiB container limit. A
  # percentage would therefore ask for a heap the container cannot hold, and
  # the JVM would be OOM-killed. So we read the cgroup limit ourselves.
  #
  # The cgroup limit inside the container is the container's own limit (Incus
  # bind-mounts it), and /proc/meminfo is masked by lxcfs to the same figure,
  # so both paths agree.
  #############################################################################
  heapStartScript = pkgs.writeShellScript "idempiere-heap-start" ''
    # The memory limit of this container, in bytes. cgroup v2 first, then v1.
    raw=0
    if [ -r /sys/fs/cgroup/memory.max ]; then
      read -r raw < /sys/fs/cgroup/memory.max
    elif [ -r /sys/fs/cgroup/memory/memory.limit_in_bytes ]; then
      read -r raw < /sys/fs/cgroup/memory/memory.limit_in_bytes
    fi
    # Accept only a plain decimal number. cgroup v2 writes "max" when the
    # limit is unset, and that has to fall back to the kernel report.
    case "$raw" in
      "" | *[!0-9]*) limit_bytes=0 ;;
      *) limit_bytes=$raw ;;
    esac

    if [ "$limit_bytes" -le 0 ]; then
      # No usable cgroup limit: fall back to the memory the kernel reports.
      mem_kb=0
      while read -r key value _rest; do
        if [ "$key" = "MemTotal:" ]; then
          mem_kb=$value
          break
        fi
      done < /proc/meminfo
      limit_bytes=$(( mem_kb * 1024 ))
    fi

    # Half the limit, in MiB, with bounds that keep a small instance usable
    # and a very large one from asking for more than the JVM can address.
    max_mb=$(( limit_bytes / 2 / 1024 / 1024 ))
    [ "$max_mb" -lt 512 ] && max_mb=512
    [ "$max_mb" -gt 65536 ] && max_mb=65536
    initial_mb=$(( max_mb / 8 ))
    [ "$initial_mb" -lt 256 ] && initial_mb=256

    # JAVA_OPTS REPLACES IDEMPIERE_JAVA_OPTIONS wholesale in
    # idempiere-server.sh, so it has to carry the whole set - including the
    # -DIDEMPIERE_HOME that myEnvironment.sh would otherwise have supplied.
    export JAVA_OPTS="-Xms''${initial_mb}M -Xmx''${max_mb}M -DIDEMPIERE_HOME=${idempiere.installDir}"
    exec ${idempiere.installDir}/idempiere-server.sh
  '';

in {
  #############################################################################
  # iDempiere systemd service
  # Note: Firewall ports handled by idempiere-nginx.nix (nginx on 80/443)
  #       Jetty (8080/8443) only accessible on localhost
  #############################################################################
  systemd.services.idempiere = {
    description = "iDempiere ERP Server";
    after = [ "network.target" "postgresql.service" ];
    requires = [ "postgresql.service" ];
    wantedBy = [ "multi-user.target" ];

    environment = {
      JAVA_HOME = "${pkgs.openjdk17}";
      IDEMPIERE_HOME = idempiere.installDir;
    };

    serviceConfig = {
      Type = "simple";
      User = idempiere.user;
      Group = idempiere.group;
      WorkingDirectory = idempiere.installDir;

      # iDempiere start/stop scripts.
      #
      # ExecStart goes through the heap-sizing wrapper, which computes the JVM
      # heap from the container's memory limit and then execs the server
      # script. It execs, so the unit's MAINPID stays the server script's
      # process and ExecStop keeps addressing the right one.
      #
      # ExecStop must name a kill binary that EXISTS. There is no /bin/kill on
      # NixOS - /bin holds nothing but the shell symlinks - so the upstream
      # "/bin/kill" made the stop step fail with 203/EXEC: systemd logged
      # "Unable to locate executable '/bin/kill'", the unit landed in `failed`
      # with Result=exit-code, and `systemctl status` reported a failure after
      # every stop. The service did stop (systemd kills the remaining cgroup
      # after ExecStop fails), but the unit's state was wrong, and that is what
      # an operator sees. `${pkgs.coreutils}/bin/kill` is the same program at a
      # path that is guaranteed to be present, because the unit references it.
      ExecStart = "${heapStartScript}";
      ExecStop = "${pkgs.coreutils}/bin/kill -SIGTERM $MAINPID";

      Restart = "on-failure";
      RestartSec = "30s";
      TimeoutStartSec = "300";
      TimeoutStopSec = "60";

      # Security hardening
      NoNewPrivileges = true;
      ProtectSystem = "strict";
      ProtectHome = "read-only";
      ReadWritePaths = [
        idempiere.installDir
        "/var/log/idempiere"
        "/tmp"
        # Storage provider directories for attachments, archives, images, DMS
        "/opt/idempiere-doc-attachment"
        "/opt/idempiere-doc-archive"
        "/opt/idempiere-doc-image"
        "/opt/idempiere-doc-dms-content"
        "/opt/idempiere-doc-dms-thumbnail"
        # ZK root folder browser (ZK_ROOT_FOLDER_BROWSER SysConfig root)
        "/opt/idempiere-folder-browser"
        # Allow opencode to write to its data directory
        "/home/idempiere/.local/share/opencode"
        "/home/idempiere/.opencode"
      ];
      PrivateTmp = true;
    };
  };
}
