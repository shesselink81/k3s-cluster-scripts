# k3s-cluster-scripts repo

A personal collection of scripts for bootstrapping/maintaining k3s clusters.

## Setup

Login with ssh to first k3s node

Clone Git Repo
```console
sudo apt update && apt install git -y
CLONE_URL="https://github.com/shesselink81/k3s-cluster-scripts.git"
git clone "$CLONE_URL"
```

Every script/stack that needs credentials reads them from a `.env` file next
to it. None of those `.env` files are committed — copy the matching
`.env.example` to `.env` and fill in your own values before running anything:

```console
cd k3s-cluster-scripts
cp k3s/.env.example k3s/.env
```

Set execute permissions on scripts in folder k3s and start k3s cluster install

```console
cd k3s
chmod +x *.sh
sudo ./create-cluster-v3.sh <IP ADDRESS K3S NODE>
```

## Setup Other K3s nodes

Login with ssh to second k3s node

Clone Git Repo
```console
sudo apt update && apt install git -y
CLONE_URL="https://github.com/shesselink81/k3s-cluster-scripts.git"
git clone "$CLONE_URL"
```

Set execute permissions on scripts in folder k3s and start k3s CP node install

```console
cd ./k3s-cluster-scripts/k3s
chmod +x *.sh
sudo ./add_k3s_node.sh <server-ip> <node-ip> <token>
#   server-ip  : IP of the existing control-plane (e.g. 192.0.2.3)
#   node-ip    : IP of THIS node (e.g. 192.0.2.6)
#   token      : contents of /var/lib/rancher/k3s/server/node-token on the first control-plane node (or the value of K3S_TOKEN if you set it manually)
```