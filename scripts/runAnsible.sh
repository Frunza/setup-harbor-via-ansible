#!/bin/sh

# Exit immediately if a simple command exits with a nonzero exit value
set -e

echo "Running Ansible playbooks..."
ansible-playbook -i ansible/inventory.ini ansible/preflight.yml
ansible-playbook -i ansible/inventory.ini ansible/mounts.yml
ansible-playbook -i ansible/inventory.ini ansible/docker.yml
ansible-playbook -i ansible/inventory.ini ansible/harbor.yml
ansible-playbook -i ansible/inventory.ini ansible/tools.yml
