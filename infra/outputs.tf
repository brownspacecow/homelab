output "kubeconfig_command" {
  value = "set -o pipefail && umask 077 && ssh ubuntu@${local.first_ip} sudo cat /etc/rancher/k3s/k3s.yaml | sed 's/127.0.0.1/${local.first_ip}/' > ../kubeconfig"
}
