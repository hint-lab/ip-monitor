#!/bin/bash

# IP监控脚本一键安装程序

set -e

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

echo "=========================================="
echo "IP监控脚本一键安装程序"
echo "=========================================="
echo ""

# 检查是否为root用户（部分操作需要sudo）
if [ "$EUID" -eq 0 ]; then
    SUDO=""
else
    SUDO="sudo"
    echo "部分操作需要sudo权限，请确保当前用户在sudo组中"
    echo ""
fi

# 获取当前用户名
CURRENT_USER=${SUDO_USER:-$USER}
if [ "$CURRENT_USER" == "root" ]; then
    echo "错误: 请不要使用root用户运行此脚本"
    exit 1
fi

echo "检测到用户: $CURRENT_USER"
echo ""

# 询问用户确认
read -p "是否使用当前用户 $CURRENT_USER? (Y/n): " confirm_user
if [[ "$confirm_user" =~ ^[Nn]$ ]]; then
    read -p "请输入用户名: " CURRENT_USER
fi

# 获取安装路径
INSTALL_DIR="/home/$CURRENT_USER/ip-monitor"
read -p "安装路径 [$INSTALL_DIR]: " input_dir
INSTALL_DIR=${input_dir:-$INSTALL_DIR}

# 获取飞书Webhook URL
echo ""
echo "请输入飞书Webhook URL（必填）"
echo "获取方式：登录飞书 -> 创建群聊 -> 添加自定义机器人 -> 选择Webhook -> 复制URL"
read -p "飞书Webhook URL: " feishu_webhook

# 验证webhook URL是否为空
if [ -z "$feishu_webhook" ]; then
    echo "错误: 飞书Webhook URL不能为空！"
    echo "请重新运行安装脚本并输入有效的Webhook URL"
    exit 1
fi

# 验证webhook URL格式
if [[ ! "$feishu_webhook" =~ ^https://open\.feishu\.cn/open-apis/bot/v2/hook/ ]]; then
    echo "警告: Webhook URL格式可能不正确"
    read -p "是否继续? (y/N): " confirm_continue
    if [[ ! "$confirm_continue" =~ ^[Yy]$ ]]; then
        echo "安装已取消"
        exit 0
    fi
fi

FEISHU_WEBHOOK="$feishu_webhook"

echo ""
echo "=========================================="
echo "安装配置信息"
echo "=========================================="
echo "用户名: $CURRENT_USER"
echo "安装路径: $INSTALL_DIR"
echo "飞书Webhook: $FEISHU_WEBHOOK"
echo "=========================================="
echo ""

read -p "确认安装? (Y/n): " confirm
if [[ "$confirm" =~ ^[Nn]$ ]]; then
    echo "安装已取消"
    exit 0
fi

# 创建安装目录
if [ "$INSTALL_DIR" != "$SCRIPT_DIR" ]; then
    echo "复制文件到 $INSTALL_DIR..."
    $SUDO mkdir -p "$INSTALL_DIR"
    $SUDO cp -r "$SCRIPT_DIR"/* "$INSTALL_DIR/"
    $SUDO chown -R $CURRENT_USER:$CURRENT_USER "$INSTALL_DIR"
    cd "$INSTALL_DIR"
fi

# 创建配置文件
echo "创建配置文件..."
cat > .ip_monitor_config <<EOF
# IP监控配置文件
# 生成时间: $(date '+%Y-%m-%d %H:%M:%S')

# 飞书Webhook URL
FEISHU_WEBHOOK_URL="$FEISHU_WEBHOOK"
EOF
chmod 600 .ip_monitor_config

# 从example文件创建实际配置文件
echo "创建systemd服务文件..."

# IP监控服务（每20分钟检查一次）
sed "s|your-user-name|$CURRENT_USER|g" ip_monitor.service.example | \
    sed "s|/home/your-user-name/ip-monitor|$INSTALL_DIR|g" > ip_monitor.service

# IP监控定时器
cp ip_monitor.timer.example ip_monitor.timer

# 每日报告服务（每天晚上10点）
sed "s|your-user-name|$CURRENT_USER|g" ip_monitor_daily.service.example | \
    sed "s|/home/your-user-name/ip-monitor|$INSTALL_DIR|g" > ip_monitor_daily.service

# 每日报告定时器
cp ip_monitor_daily.timer.example ip_monitor_daily.timer

# 确保脚本可执行
chmod +x ip_monitor.sh

# 安装systemd服务
echo "安装systemd服务..."
$SUDO cp ip_monitor.service /etc/systemd/system/
$SUDO cp ip_monitor.timer /etc/systemd/system/
$SUDO cp ip_monitor_daily.service /etc/systemd/system/
$SUDO cp ip_monitor_daily.timer /etc/systemd/system/

# 重新加载systemd
echo "重新加载systemd配置..."
$SUDO systemctl daemon-reload

# 启用并启动服务
echo "启用并启动服务..."
$SUDO systemctl enable ip_monitor.timer
$SUDO systemctl enable ip_monitor_daily.timer
$SUDO systemctl start ip_monitor.timer
$SUDO systemctl start ip_monitor_daily.timer

# 测试运行
echo ""
echo "执行测试运行..."
bash ip_monitor.sh

echo ""
echo "=========================================="
echo "安装完成！"
echo "=========================================="
echo ""
echo "服务状态:"
$SUDO systemctl status ip_monitor.timer --no-pager -l | head -5
echo ""
$SUDO systemctl status ip_monitor_daily.timer --no-pager -l | head -5
echo ""
echo "查看日志:"
echo "  tail -f $INSTALL_DIR/ip_monitor.log"
echo ""
echo "查看服务状态:"
echo "  sudo systemctl status ip_monitor.timer"
echo "  sudo systemctl status ip_monitor_daily.timer"
echo ""
echo "查看下次执行时间:"
echo "  sudo systemctl list-timers | grep ip_monitor"
echo ""
echo "=========================================="

