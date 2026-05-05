# Setup Harbor via Docker and Ansible

## Goal

Set up `Harbor` via `Ansible` and `Docker`.

Note: `Ansible` needs SSH access to the target machine. You can find out how to configure SSH access in the docker container at [https://github.com/Frunza/configure-docker-container-with-ssh-access](https://github.com/Frunza/configure-docker-container-with-ssh-access)

## Prerequisites

A Linux or MacOS machine for local development. If you are running Windows, you first need to set up the *Windows Subsystem for Linux (WSL)* environment.

You need `docker cli` on your machine for testing purposes, and/or on the machines that run your pipeline.
You can check this by running the following command:
```sh
docker --version
```

A virtual machine that you can use to set up `Harbor`. I am using an `Ubuntu` virtual machine in this tutorial.

## Containerization preparation

Let's prepare the setup to run everything in containers. First, let's create a `Dockerfile` where we set up `Ansible`:
```sh
FROM alpine:3.18.0

# Define the environment variable
ARG SSH_PRIVATE_KEY
# Create the .ssh directory if it doesn't exist
RUN mkdir -p /root/.ssh
# Write the private key content to id_rsa file
RUN echo "$SSH_PRIVATE_KEY" | tr -d '\r' > /root/.ssh/id_rsa && chmod 600 /root/.ssh/id_rsa

# Install ansible
RUN apk --no-cache add ansible=7.5.0-r0

# Copy scripts to the expected location
COPY ./scripts /app
# Copy ansible to the expected location
COPY ./ansible /app/ansible
```
Here we first add an SSH key via a build argument, which we provide as an environment variable. We then create the directory and copy the content of the argument into a file at the correct location. The next step is to install `Ansible`, which we do by using a fixed version. At the end we copy our own stuff.

Now we can create a `Docker` compose file with a service that runs `Ansible`:
```yaml
services:
  main:
    image: ansibleharborinstall
    network_mode: host
    working_dir: /app
    environment:
      - HARBOR_PASSWORD=${HARBOR_PASSWORD}
      # location of ansible config: https://docs.ansible.com/ansible/latest/reference_appendices/config.html#ansible-configuration-settings-locations
      - ANSIBLE_CONFIG=/app/ansible/ansible.cfg
    entrypoint: ["sh", "-c"]
    command: ["sh runAnsible.sh"]
```
The service is called *main*, and it runs a script for `Ansible`. We also have an environment variable with the `Harbor` password needed during configuration.

The *runAnsible.sh* script just runs our `Ansible` playbooks:
```sh
#!/bin/sh

# Exit immediately if a simple command exits with a nonzero exit value
set -e

echo "Running Ansible playbooks..."
ansible-playbook -i ansible/inventory.ini ansible/preflight.yml
ansible-playbook -i ansible/inventory.ini ansible/mounts.yml
ansible-playbook -i ansible/inventory.ini ansible/docker.yml
ansible-playbook -i ansible/inventory.ini ansible/harbor.yml
ansible-playbook -i ansible/inventory.ini ansible/tools.yml
```

First of all, let's go over the validation playbook:
```yaml
# ansible/preflight.yml
- name: Validate inventory
  hosts: localhost
  gather_facts: false

  tasks:
    - name: Ensure exactly one server exists
      ansible.builtin.assert:
        that:
          - groups['harbor'] is defined
          - groups['harbor'] | length == 1
        fail_msg: "Inventory must define exactly one host in [harbor]"
```
Here we only check that we have exactly one machine where we want to install `Harbor`.

Let's create some basic `Ansible` configuration:
```sh
# ansible/ansible.cfg
[defaults]
host_key_checking = False
remote_user = ubuntu
interpreter_python = auto_silent

[privilege_escalation]
become = True
become_method = sudo
become_user = root
```
Depending on your virtual machines, you might want to set the *remote_user* to root also, if you so desire.
The inventory file can look like:
```sh
# ansible/inventory.ini
[harbor]
192.168.2.1
```
Don't forget to update the host with your target virtual machine.

## Implementation

`Harbor` stores a lot of data, which you should put in a mount, so let's prepare one first for `Harbor` to use:
```yaml
# ansible/mounts.yml
- name: Prepare mounts
  hosts:
    - harbor
  gather_facts: true
  become: yes
  vars_files:
    - harborVars.yml
  vars:
    harborStoragePath: "/dev/sdb1"
    mountType: "ext4"
  tasks:
    - name: Create harbor mount directory
      file:
        path: "{{ harborBaseDir }}"
        state: directory

    - name: Create data-harbor.mount file
      template:
        src: templates/data-harbor.mount.j2
        dest: /etc/systemd/system/data-harbor.mount
        mode: '0644'

    - name: Reload systemd manager configuration
      systemd:
        daemon_reload: yes

    - name: Start and enable data-harbor.mount
      systemd:
        name: data-harbor.mount
        enabled: yes
        state: started
        daemon_reload: yes
```
Here we also use the *harborVars.yml* file with some extra variables for `Harbor`:
```sh
harborServiceName: "harbor"
harborHostname: "harbor.mycompany.com"
harborVersion: v2.11.1
harborPrepareDir: /var/lib/harbor
harborBaseDir: /data/harbor
harborDataDir: "{{ harborBaseDir }}/data"
harborDatabaseDir: "{{ harborDataDir }}/database"
harborRegistryDir: "{{ harborDataDir }}/registry"
harborSecretDir: "{{ harborDataDir }}/secret"
harborLogDir: "{{ harborBaseDir }}/log"
```
You should change the `Harbor` hostname with something that works for you. Feel free to change some of the other paths also. Note that the `Harbor` version is pinned.
In the first task of the playbook we just create a base directory for `Harbor`.
The second task creates a mount file for `Harbor` using a `Jinja2` template that looks like:
```sh
[Unit]
Description=Mount harbor
After=network.target

[Mount]
What={{ harborStoragePath }}
Where={{ harborBaseDir }}
Type={{ mountType }}
Options=_netdev,auto

[Install]
WantedBy=multi-user.target
```
Make sure to use a real disk here, that is persistent across restarts. If you are just playing around, you can choose something like */dev/loop8* for testing purposes.
The third task `systemd`, which will pick up the mount based on naming and location, and the fourth task starts the mount and makes sure it also starts across restarts.

The third playbook sets up `Docker`:
```yaml
# ansible/docker.yml
- name: Setup Docker
  hosts:
    - harbor
  gather_facts: true
  become: true
  vars:
    dockerVersion: "5:29.4.0-1~ubuntu.22.04~jammy"

  tasks:
    - name: Update apt cache
      apt:
        update_cache: yes
        cache_valid_time: 3600

    - name: Install required packages
      apt:
        name:
          - ca-certificates
          - curl
          - gnupg
        state: present

    - name: Create keyrings directory
      file:
        path: /etc/apt/keyrings
        state: directory
        mode: '0755'

    - name: Add Docker GPG key
      get_url:
        url: https://download.docker.com/linux/ubuntu/gpg
        dest: /etc/apt/keyrings/docker.asc
        mode: '0644'

    - name: Add Docker repository
      apt_repository:
        repo: "deb [signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu {{ ansible_distribution_release }} stable"
        state: present
      register: dockerRepo

    - name: Update apt cache after adding Docker repo
      apt:
        update_cache: yes
      when: dockerRepo.changed

    - name: Remove hold from Docker packages
      dpkg_selections:
        name: "{{ item }}"
        selection: install
      loop:
        - docker-ce
        - docker-ce-cli
        - containerd.io
        - docker-compose-plugin

    - name: Install specific Docker version
      apt:
        name:
          - "docker-ce={{ dockerVersion }}"
          - "docker-ce-cli={{ dockerVersion }}"
          - containerd.io
          - docker-compose-plugin
        state: present
        allow_downgrade: yes

    - name: Hold Docker packages
      dpkg_selections:
        name: "{{ item }}"
        selection: hold
      loop:
        - docker-ce
        - docker-ce-cli
        - containerd.io
        - docker-compose-plugin

    - name: Ensure Docker service is enabled and running
      systemd:
        name: docker
        enabled: yes
        state: started
```
You can find a tutorial about how to properly set up `Docker` in a virtual machine at [https://github.com/Frunza/setup-docker-via-ansible](https://github.com/Frunza/setup-docker-via-ansible), so I am not going to go into details here.

The fourth playbook prepares `Harbor` for installation:
```yaml
# ansible/harbor.yml
- name: prepare Harbor
  hosts:
    - harbor
  gather_facts: true
  become: yes
  vars_files:
    - harborVars.yml
  tasks:        
    - name: Ensure {{ harborPrepareDir }} directory exists
      file:
        path: "{{ harborPrepareDir }}"
        state: directory

    - name: Download Harbor installer
      get_url:
        url: "https://github.com/goharbor/harbor/releases/download/{{ harborVersion }}/harbor-offline-installer-{{ harborVersion }}.tgz"
        dest: "{{ harborPrepareDir }}/harbor-offline-installer-{{ harborVersion }}.tgz"
        force: no

    - name: Ensure Harbor version directory exists
      file:
        path: "{{ harborPrepareDir }}/harbor-{{ harborVersion }}"
        state: directory

    - name: Extract Harbor installer
      unarchive:
        src: "{{ harborPrepareDir }}/harbor-offline-installer-{{ harborVersion }}.tgz"
        dest: "{{ harborPrepareDir }}/harbor-{{ harborVersion }}"
        remote_src: yes
        creates: "{{ harborPrepareDir }}/harbor-{{ harborVersion }}/harbor/harbor.yml.tmpl"

    - name: Copy Harbor template
      copy:
        src: "{{ harborPrepareDir }}/harbor-{{ harborVersion }}/harbor/harbor.yml.tmpl"
        dest: "{{ harborPrepareDir }}/harbor-{{ harborVersion }}/harbor/harbor.yml"
        remote_src: yes

    - name: Update admin password
      lineinfile:
        path: "{{ harborPrepareDir }}/harbor-{{ harborVersion }}/harbor/harbor.yml"
        regexp: 'harbor_admin_password:'
        line: 'harbor_admin_password: {{ lookup("env", "HARBOR_PASSWORD") }}'

    - name: Comment hostname
      lineinfile:
        path: "{{ harborPrepareDir }}/harbor-{{ harborVersion }}/harbor/harbor.yml"
        regexp: '^hostname:'
        line: "hostname: {{ harborHostname }}"

    - name: Update external url
      lineinfile:
        path: "{{ harborPrepareDir }}/harbor-{{ harborVersion }}/harbor/harbor.yml"
        regexp: '^# external_url:'
        line: 'external_url: https://{{ harborHostname }}'

    - name: Comment https
      lineinfile:
        path: "{{ harborPrepareDir }}/harbor-{{ harborVersion }}/harbor/harbor.yml"
        regexp: '^https:'
        line: '#https:'

    - name: Comment https port
      lineinfile:
        path: "{{ harborPrepareDir }}/harbor-{{ harborVersion }}/harbor/harbor.yml"
        regexp: '^  port: 443'
        line: '#  port: 443'

    - name: Comment certificate
      lineinfile:
        path: "{{ harborPrepareDir }}/harbor-{{ harborVersion }}/harbor/harbor.yml"
        regexp: '^  certificate:'
        line: '#  certificate: /your/certificate/path'
      
    - name: Comment key
      lineinfile:
        path: "{{ harborPrepareDir }}/harbor-{{ harborVersion }}/harbor/harbor.yml"
        regexp: '^  private_key:'
        line: '#  private_key: /your/private/key/path'

    - name: Update data volume
      lineinfile:
        path: "{{ harborPrepareDir }}/harbor-{{ harborVersion }}/harbor/harbor.yml"
        regexp: '^data_volume:'
        line: 'data_volume: {{ harborDataDir }}'

    - name: Ensure Harbor data directory exists
      file:
        path: "{{ harborDataDir }}"
        state: directory

    - name: Update trivy security check
      lineinfile:
        path: "{{ harborPrepareDir }}/harbor-{{ harborVersion }}/harbor/harbor.yml"
        regexp: '^  security_check:'
        line: '  security_check: vuln, config, secret'

    - name: Ensure Harbor log directory exists
      file:
        path: "{{ harborLogDir }}"
        state: directory

    - name: Update log location
      lineinfile:
        path: "{{ harborPrepareDir }}/harbor-{{ harborVersion }}/harbor/harbor.yml"
        regexp: '^    location:'
        line: '    location: {{ harborLogDir }}'

    - name: Create docker-compose.yml
      shell: "./prepare"
      args:
        chdir: "{{ harborPrepareDir }}/harbor-{{ harborVersion }}/harbor/"
```
The first task creates a preparation directory for `Harbor` and the second task downloads the `Harbor` installer in it.
The third task creates a new directory for the specific version that was downloaded and the fourth task extracts the installation file in the newly created directory.
The fifth task copies the `Harbor` original configuration to a file with the final name, and the next tasks make replacements to the configuration file. Here you can add or remove tasks to add configuration that fits for you. This setup assumes you take care of *https* outside the virtual machine that is configured by `Ansible`. If you are just playing around at this point, you can use *http* instead.
The last task runs a preparation script provided by `Harbor` which generates the *docker-compose.yml* file with your custom configuration.

The last playbook sets up tools, including `Harbor`:
```yaml
# ansible/tools.yml
- name: prepare tooling
  hosts: harbor
  gather_facts: true
  become: yes
  vars_files:
    - harborVars.yml
  tasks:
    - name: Ensure NFS client is installed
      apt:
        name: nfs-common
        state: present

    - name: Create systemd unit file for Harbor
      copy:
        dest: "/etc/systemd/system/{{ harborServiceName }}.service"
        owner: root
        group: root
        mode: '0644'
        content: |
          [Unit]
          Description=Start Harbor Docker Compose
          Requires=docker.service
          After=docker.service

          [Service]
          Type=oneshot
          RemainAfterExit=yes
          WorkingDirectory={{ harborPrepareDir }}/harbor-{{ harborVersion }}/harbor
          ExecStart=docker compose up -d
          ExecStop=docker compose down -v
          TimeoutStartSec=0

          [Install]
          WantedBy=multi-user.target

    - name: Reload systemd to pick up new Harbor service
      command: systemctl daemon-reload

    - name: Enable Harbor service to start on boot
      systemd:
        name: "{{ harborServiceName }}"
        enabled: yes

    - name: Start Harbor service immediately
      systemd:
        name: "{{ harborServiceName }}"
        state: started
```
The first task installs `nfs-common`.
The second task creates a `systemd` unit file for `Harbor`. The third task reloads `system` so that the `Harbor` service is picked up. The fourth tasks configures the `Harbor` service to start at boot, and the last task makes sure that the `Harbor` service is started.

You can run everything with a script that looks like:
```sh
#!/bin/sh

# Exit immediately if a simple command exits with a nonzero exit value
set -e

docker build --build-arg SSH_PRIVATE_KEY="$SSH_PRIVATE_KEY" -t ansibleharborinstall .
docker compose -f dockerCompose.yml run --rm main
```

Do not forget to set up *https* for *harbor.mycompany.com*.

## Trying things out

Now you can access `Harbor` in your browser at *https://harbor.mycompany.com*. This will open the login page. You can also access the login page via the IP. The initial user is *admin*, and the password is the content of your HARBOR_PASSWORD environment variable.

## Considerations

If you are just testing this, and there is no real domain as declared in the `Harbor` hostname, you can add a host locally and point it to the IP of the virtual machine:
```sh
sudo nano /etc/hosts
```
, and add something like:
```sh
192.168.2.1 harbor.mycompany.com
```
Do not forget to use the IP of your virtual machine.
You can test this by calling:
```sh
ping harbor.mycompany.com
```
