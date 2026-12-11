# Shared by backup.sh and restore.sh.
CONTEXT="" # Empty uses the active kubectl context.
NS="open-webui"
SET="open-webui"

umask 077
HELPER=""
restart=0
phase=""
step="checking arguments"
result=""
tmp=""

fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }
kube() { kubectl --context "$CONTEXT" --namespace "$NS" "$@"; }
sts_field() { kube get "statefulset/$SET" -o "jsonpath=$1"; }

check_archive() {
    gzip -t "$1" || return 1
    tar -tzf "$1" | awk '
        { sub(/^\.\//, "") }
        /^webui\.db$/ { db = 1 }
        /^\// || /(^|\/)\.\.(\/|$)/ || /^owui-staging(\/|$)/ || /^owui-prev-/ { bad = 1 }
        END { exit (!db || bad) }
    '
}

cleanup() {
    local status=$?
    if [[ -n $tmp ]]; then rm -rf -- "$tmp" || status=1; fi
    if [[ -n $HELPER ]]; then
        case $phase in
            staging) kube exec "$HELPER" -- rm -rf /data/owui-staging || status=1 ;;
            replacing)
                restart=0
                printf 'Data may be incomplete. %s is still stopped; retry with a known-good backup before starting it.\n' "$SET" >&2
                ;;
        esac
        # Hold the maintenance pod name until the replica count is restored.
        if (( restart )); then
            printf 'Restarting StatefulSet %s...\n' "$SET" >&2
            kube scale "statefulset/$SET" --current-replicas=0 --replicas=1 || {
                printf 'Could not restart StatefulSet %s; check its replica count.\n' "$SET" >&2
                status=1
            }
        fi
        kube delete pod "$HELPER" --ignore-not-found --timeout=120s || {
            printf 'Could not remove maintenance pod %s.\n' "$HELPER" >&2
            status=1
        }
        if (( restart && !status )); then
            kube rollout status "statefulset/$SET" --timeout=300s || {
                printf 'Could not confirm StatefulSet %s is ready.\n' "$SET" >&2
                status=1
            }
        fi
    fi

    if (( !status )); then
        if (( restart )); then
            printf 'StatefulSet %s is ready.\n' "$SET"
        else
            printf 'StatefulSet %s was already stopped and was left stopped.\n' "$SET"
        fi
        printf '%s succeeded: %s\n' "$operation" "$result"
    elif [[ -n $result ]]; then
        printf '%s data step succeeded, but cleanup or restart failed: %s\n' "$operation" "$result" >&2
    else
        printf '%s failed while %s (exit %s).\n' "$operation" "$step" "$status" >&2
    fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

start_maintenance() {
    local read_only=$1 pod="$SET-data-maintenance" mount volume claim image replicas
    local container='.spec.template.spec.containers[?(@.name=="open-webui")]'
    local mounts="$container"'.volumeMounts[?(@.mountPath=="/app/backend/data")]'
    step="finding the Open WebUI data volume"
    CONTEXT=${CONTEXT:-$(kubectl config current-context)}
    mount=$(sts_field "{range $mounts}{.name}{'|'}{.subPath}{.subPathExpr}{'\n'}{end}")
    volume=${mount%%|*}
    [[ -n $volume && $mount == "$volume|" ]] || fail "Expected one direct mount at /app/backend/data on $SET"
    claim=$(sts_field "{.spec.ordinals.start}{'|'}{.spec.volumeClaimTemplates[?(@.metadata.name==\"$volume\")].metadata.name}{'|'}{.spec.template.spec.volumes[?(@.name==\"$volume\")].persistentVolumeClaim.claimName}")
    [[ $claim == '||'?* || $claim == '0||'?* ]] || fail "Expected an explicit data claim and a default pod ordinal on $SET"
    claim=${claim##*|}
    image=$(sts_field "{$container.image}")
    [[ -n $image ]] || fail "Cannot find the Open WebUI image on $SET"

    printf 'Target: %s / %s / %s (claim: %s)\n' "$CONTEXT" "$NS" "$SET" "$claim" >&2
    # Creating the fixed-name pod also reserves this target for the operation.
    step="creating the maintenance pod"
    kube create -f - <<EOF
apiVersion: v1
kind: Pod
metadata:
  name: $pod
spec:
  restartPolicy: Never
  automountServiceAccountToken: false
  containers:
    - name: maintenance
      image: "$image"
      command: ["sh", "-ec"]
      args:
        - |
          if [ "$read_only" = true ]; then
            until [ -e /backup/start ]; do sleep 1; done
            umask 077
            if [ ! -s /data/webui.db ] || [ -L /data/webui.db ]; then
              echo 'Expected a non-empty, regular webui.db in the data volume.' >&2
              exit 1
            fi
            tar -czf /backup/archive.tmp --exclude='./owui-staging' --exclude='./owui-prev-*' -C /data .
            mv /backup/archive.tmp /backup/archive.tar.gz
          fi
          exec sleep infinity
      volumeMounts:
        - {name: data, mountPath: /data, readOnly: $read_only}
        - {name: backup, mountPath: /backup}
  volumes:
    - name: backup
      emptyDir: {}
    - name: data
      persistentVolumeClaim: {claimName: "$claim", readOnly: $read_only}
EOF
    HELPER=$pod
    step="stopping Open WebUI"
    replicas=$(sts_field '{.spec.replicas}')
    case $replicas in
        0) ;;
        1) kube scale "statefulset/$SET" --current-replicas=1 --replicas=0; restart=1 ;;
        *) fail "Expected zero or one replica on $SET" ;;
    esac
    kube wait --for=delete pod --field-selector="metadata.name=$SET-0" --timeout=120s
    step="waiting for the maintenance pod to be ready"
    kube wait --for=condition=Ready "pod/$HELPER" --timeout=300s
}
