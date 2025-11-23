#!/bin/bash

# IP变化监控脚本
# 每20分钟检测一次IP变化，如果有变化则每天报告一次

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IP_FILE="$SCRIPT_DIR/.current_ip"
LOG_FILE="$SCRIPT_DIR/ip_monitor.log"
LAST_REPORT_FILE="$SCRIPT_DIR/.last_report_date"
CONFIG_FILE="$SCRIPT_DIR/.ip_monitor_config"

# 加载配置文件
if [ -f "$CONFIG_FILE" ]; then
    source "$CONFIG_FILE"
else
    log_message "警告: 配置文件 $CONFIG_FILE 不存在，请先运行 install.sh 进行安装"
fi

# 飞书 Webhook URL（必须配置）
FEISHU_WEBHOOK_URL="${FEISHU_WEBHOOK_URL:-}"

# 检查Webhook URL是否配置
if [ -z "$FEISHU_WEBHOOK_URL" ]; then
    log_message "错误: 飞书Webhook URL未配置，请在 $CONFIG_FILE 中配置 FEISHU_WEBHOOK_URL"
    exit 1
fi

# 获取当前公网IP
get_current_ip() {
    curl -s ifconfig.me 2>/dev/null || curl -s ipinfo.io/ip 2>/dev/null || echo "无法获取公网IP"
}

# 记录日志
log_message() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

# 检查今天是否已经报告过
should_report() {
    local today=$(date '+%Y-%m-%d')
    if [ -f "$LAST_REPORT_FILE" ]; then
        local last_report=$(cat "$LAST_REPORT_FILE")
        if [ "$last_report" == "$today" ]; then
            return 1  # 今天已经报告过
        fi
    fi
    return 0  # 今天还没报告过
}

# 记录今天的报告
mark_reported() {
    echo "$(date '+%Y-%m-%d')" > "$LAST_REPORT_FILE"
}

# 获取服务器状态
get_server_status() {
    local status=""
    # CPU使用率
    local cpu_usage=$(top -bn1 | grep "Cpu(s)" | sed "s/.*, *\([0-9.]*\)%* id.*/\1/" | awk '{print 100 - $1}')
    # 内存使用率
    local mem_info=$(free | grep Mem)
    local mem_total=$(echo $mem_info | awk '{print $2}')
    local mem_used=$(echo $mem_info | awk '{print $3}')
    local mem_usage=$(awk "BEGIN {printf \"%.1f\", ($mem_used/$mem_total)*100}")
    # 磁盘使用率
    local disk_usage=$(df -h / | awk 'NR==2 {print $5}' | sed 's/%//')
    # 负载
    local load=$(uptime | awk -F'load average:' '{print $2}' | awk '{print $1}' | sed 's/,//')
    
    status="CPU: ${cpu_usage}% | 内存: ${mem_usage}% | 磁盘: ${disk_usage}% | 负载: ${load}"
    echo "$status"
}

# 发送飞书消息
send_feishu_message() {
    local title="$1"
    local content="$2"
    local msg_type="${3:-info}"  # info, warning, error
    
    # 根据消息类型选择颜色
    local color=""
    case "$msg_type" in
        warning)
            color="orange"
            ;;
        error)
            color="red"
            ;;
        *)
            color="blue"
            ;;
    esac
    
    # 构建完整的消息内容
    local full_content="${content}

**时间:** $(date '+%Y-%m-%d %H:%M:%S')
**主机:** $(hostname)"
    
    # 使用飞书post格式（支持富文本，但不支持markdown语法）
    # 或者使用text格式（纯文本，简单可靠）
    # 注意：飞书webhook v2的text类型不支持markdown渲染，只能显示纯文本
    local json_data=$(python3 <<PYTHON_EOF
import json
import sys

try:
    title = """${title}"""
    content = """${full_content}"""
    
    # 将markdown格式转换为纯文本（移除markdown标记）
    # 因为飞书text类型不支持markdown
    plain_content = content.replace("**", "").replace("`", "").replace("*", "")
    
    # 使用text格式（最兼容）
    data = {
        "msg_type": "text",
        "content": {
            "text": f"{title}\n\n{plain_content}"
        }
    }
    
    print(json.dumps(data, ensure_ascii=False))
except Exception as e:
    # 如果Python失败，使用最简单的格式
    import json
    title = """${title}"""
    content = """${full_content}"""
    plain_content = content.replace("**", "").replace("`", "").replace("*", "")
    data = {
        "msg_type": "text",
        "content": {
            "text": f"{title}\n\n{plain_content}"
        }
    }
    print(json.dumps(data, ensure_ascii=False))
PYTHON_EOF
)
    
    # 如果Python不可用，使用简单的text格式（手动转义）
    if [ $? -ne 0 ] || [ -z "$json_data" ]; then
        local plain_content=$(echo "$full_content" | sed 's/\*\*//g' | sed 's/`//g' | sed 's/\*//g')
        local plain_title=$(echo "$title" | sed 's/\*\*//g' | sed 's/`//g')
        local escaped_text=$(echo -e "${plain_title}\n\n${plain_content}" | sed 's/\\/\\\\/g' | sed 's/"/\\"/g' | sed ':a;N;$!ba;s/\n/\\n/g')
        json_data="{\"msg_type\":\"text\",\"content\":{\"text\":\"$escaped_text\"}}"
    fi
    
    local response=$(curl -s -w "\nHTTP_CODE:%{http_code}" -X POST "$FEISHU_WEBHOOK_URL" \
        -H "Content-Type: application/json" \
        -d "$json_data" 2>&1)
    
    local http_code=$(echo "$response" | grep "HTTP_CODE" | cut -d: -f2)
    local body=$(echo "$response" | sed '/HTTP_CODE/d')
    
    # 记录响应信息（用于调试）
    log_message "飞书API响应: HTTP $http_code"
    if [ -n "$body" ]; then
        log_message "响应内容: $body"
    fi
    
    if [ "$http_code" == "200" ] || [ "$http_code" == "0" ]; then
        # 检查响应中是否包含错误信息
        if echo "$body" | grep -q '"code":0' || [ -z "$body" ]; then
            log_message "飞书消息发送成功"
            return 0
        else
            log_message "飞书消息发送可能失败，响应: $body"
            return 1
        fi
    else
        log_message "飞书消息发送失败: HTTP $http_code, 响应: $body"
        return 1
    fi
}

# 发送IP变化报告
report_ip_change() {
    local old_ip="$1"
    local new_ip="$2"
    local server_status=$(get_server_status)
    
    local content="**IP地址变化通知**

**旧IP:** \`$old_ip\`
**新IP:** \`$new_ip\`

**服务器状态:**
$server_status"
    
    send_feishu_message "IP地址变化通知" "$content" "warning"
}

# 发送每日报告
report_daily_status() {
    local current_ip="$1"
    local server_status=$(get_server_status)
    
    local content="**每日服务器状态报告**

**当前公网IP:** \`$current_ip\`

**服务器状态:**
$server_status"
    
    send_feishu_message "每日服务器状态报告" "$content" "info"
}

# 发送测试消息
send_test_message() {
    local current_ip=$(get_current_ip)
    local server_status=$(get_server_status)
    
    local content="**Webhook测试消息**

这是一条测试消息，用于验证飞书Webhook配置是否正确。

**当前公网IP:** \`$current_ip\`

**服务器状态:**
$server_status

**测试时间:** $(date '+%Y-%m-%d %H:%M:%S')

如果收到此消息，说明Webhook配置成功！✅"
    
    log_message "发送测试消息到飞书..."
    if send_feishu_message "Webhook测试消息" "$content" "info"; then
        log_message "测试消息发送成功！请检查飞书群聊是否收到消息。"
        return 0
    else
        log_message "测试消息发送失败！请检查Webhook URL是否正确。"
        return 1
    fi
}

# 主函数
main() {
    # 检查是否是测试模式
    if [ "$1" == "--test" ] || [ "$1" == "-t" ]; then
        log_message "========== 飞书Webhook测试模式 =========="
        send_test_message
        exit $?
    fi
    
    # 检查是否是每日报告模式
    if [ "$1" == "--daily-report" ]; then
        log_message "执行每日报告..."
        current_ip=$(get_current_ip)
        if [ "$current_ip" == "无法获取公网IP" ] || [ -z "$current_ip" ]; then
            log_message "警告: 无法获取公网IP，跳过每日报告"
            exit 1
        fi
        report_daily_status "$current_ip"
        exit 0
    fi
    
    # 显示帮助信息
    if [ "$1" == "--help" ] || [ "$1" == "-h" ]; then
        echo "IP监控脚本使用说明"
        echo ""
        echo "用法: $0 [选项]"
        echo ""
        echo "选项:"
        echo "  --test, -t           发送测试消息到飞书，验证Webhook配置"
        echo "  --daily-report       执行每日状态报告"
        echo "  --help, -h           显示此帮助信息"
        echo ""
        echo "无参数时执行正常的IP检查"
        exit 0
    fi
    
    # 正常的IP检查模式
    current_ip=$(get_current_ip)
    
    # 检查是否成功获取IP
    if [ "$current_ip" == "无法获取公网IP" ] || [ -z "$current_ip" ]; then
        log_message "警告: 无法获取公网IP，跳过本次检查"
        exit 1
    fi
    
    # 读取上次记录的IP
    if [ -f "$IP_FILE" ]; then
        previous_ip=$(cat "$IP_FILE")
    else
        previous_ip=""
    fi
    
    # 比较IP是否变化
    if [ "$current_ip" != "$previous_ip" ]; then
        if [ -z "$previous_ip" ]; then
            # 首次运行，记录IP
            echo "$current_ip" > "$IP_FILE"
            log_message "首次记录IP: $current_ip"
        else
            # IP发生变化
            log_message "检测到IP变化: $previous_ip -> $current_ip"
            
            # IP变化时立即发送飞书通知
            log_message "========== IP变化报告 =========="
            log_message "IP已从 $previous_ip 变更为 $current_ip"
            log_message "变化时间: $(date '+%Y-%m-%d %H:%M:%S')"
            log_message "=================================="
            
            # 发送飞书通知
            report_ip_change "$previous_ip" "$current_ip"
            
            # 检查今天是否应该报告（用于日志记录）
            if should_report; then
                mark_reported
            fi
            
            # 更新记录的IP
            echo "$current_ip" > "$IP_FILE"
        fi
    else
        log_message "IP未变化: $current_ip"
    fi
}

# 执行主函数
main "$@"

