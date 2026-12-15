#!/usr/bin/env bash
set -euo pipefail

fail() { printf 'Ошибка: %s\n' "$*" >&2; exit 1; }

if [[ $# != 1 || ( ${1:-} != create && ${1:-} != delete ) ]]; then
    echo "Использование: $0 create|delete" >&2
    echo "create — развернуть магазин, delete — удалить ресурсы магазина." >&2
    exit 2
fi
for tool in yc jq; do
    command -v "$tool" >/dev/null || fail "Установите $tool"
done

folder_id=$(yc config get folder-id) || fail "Проверьте yc init"
[[ -n $folder_id ]] || fail "Выберите каталог через yc init"
folder=$(yc resource-manager folder get --id "$folder_id" --format json |
    jq -er '.name | strings | select(length > 0)') || fail "Не удалось определить имя каталога"
echo "Каталог: $folder"
zone=ru-central1-d
network=$folder-network
subnet=$folder-subnet
vm=$folder-docker-engine
disk=$vm-boot-disk
key=$HOME/.ssh/$vm

exists() {
    local items found
    items=$(yc "$1" "$2" list --format json) || fail "Не удалось получить список $1 $2"
    found=$(jq -r --arg name "$3" 'if type == "array" then any(.[]; .name == $name)
        else error("Ожидался список ресурсов") end' <<< "$items") || fail "Ошибка ответа yc для $3"
    [[ $found == true || $found == false ]] || fail "Пустой ответ yc для $3"
    [[ $found == true ]]
}

create_if_missing() {
    local service=$1 type=$2 name=$3
    shift 3
    if exists "$service" "$type" "$name"; then
        echo "Уже существует: $name"
    else
        yc "$service" "$type" create --name "$name" "$@" >/dev/null ||
            fail "Не удалось создать $name"
        echo "Создано: $name"
    fi
}

remove_if_present() {
    if exists "$1" "$2" "$3"; then
        yc "$1" "$2" delete --name "$3" >/dev/null || fail "Не удалось удалить $3"
        echo "Удалено: $3"
    else
        echo "Отсутствует: $3"
    fi
}

if [[ $1 == delete ]]; then
    remove_if_present compute instance "$vm"
    # Диск обычно удаляется вместе с ВМ.
    remove_if_present compute disk "$disk"
    remove_if_present vpc subnet "$subnet"
    remove_if_present vpc network "$network"
    exit 0
fi

missing=0
for path in "$key" "$key.pub"; do
    if [[ ! -f $path ]]; then
        echo "Ошибка: отсутствует файл $path" >&2
        missing=1
    fi
done
if (( missing )); then exit 1; fi

create_if_missing vpc network "$network"
create_if_missing vpc subnet "$subnet" --network-name "$network" --zone "$zone" --range 192.168.10.0/24

if exists compute instance "$vm"; then
    echo "Уже существует: $vm"
    exists compute disk "$disk" || fail "У существующей ВМ не найден ожидаемый диск $disk"
    echo "Уже существует: $disk"
else
    # Не подключаем произвольный оставшийся диск с неизвестным содержимым.
    if exists compute disk "$disk"; then
        fail "Диск $disk уже существует без ВМ. Проверьте его принадлежность перед очисткой."
    fi
    # Временный файл содержит только Compose, состояние облака не сохраняется.
    spec=$(mktemp) || fail "Не удалось создать временный файл"
    trap 'rm -f -- "$spec"' EXIT
    cat > "$spec" <<'YAML'
version: "3.8"
services:
  postgres:
    image: postgres:15
    restart: always
    environment:
      POSTGRES_USER: root
      POSTGRES_PASSWORD: root
      POSTGRES_DB: bookstore
  bookstore:
    image: jmix/jmix-bookstore
    restart: always
    depends_on:
      - postgres
    environment:
      MAIN_DATASOURCE_URL: jdbc:postgresql://postgres/bookstore
    ports:
      - "8080:8080"
YAML
    yc compute instance create --name "$vm" --hostname "$vm" --zone "$zone" \
        --platform standard-v3 --cores 2 --core-fraction 20 --memory 8 --preemptible \
        --create-boot-disk "name=$disk,type=network-ssd,size=25,image-folder-id=standard-images,image-family=container-optimized-image,auto-delete=true" \
        --network-interface "subnet-name=$subnet,nat-ip-version=ipv4" \
        --ssh-key "$key.pub" --metadata-from-file "docker-compose=$spec" >/dev/null ||
        fail "Не удалось создать ВМ $vm с диском $disk"
    echo "Создано: $vm, $disk"
fi

ip=$(yc compute instance get --name "$vm" --format json |
    jq -er '.network_interfaces[0].primary_v4_address.one_to_one_nat.address | strings | select(length > 0)') ||
    fail "Не удалось получить публичный IP. Проверьте состояние ВМ."
echo "ssh -i ~/.ssh/$vm yc-user@$ip"
echo "http://$ip:8080"
