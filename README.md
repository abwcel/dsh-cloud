# dsh-cloud

在 GitHub Codespaces 免费额度里跑 DeepSeek Harness (dsh) Web 的容器配置。

- 免费额度：个人账号 120 core-hours/月 + 15 GB-month 存储
- 2 核机器约可跑 60 小时/月；空闲自动停（默认 30 分钟，设置里可调到 240 分钟）
- 端口 3080 由 Codespaces 转发成 HTTPS 域名，手机浏览器直接打开

## 取访问地址

```bash
cat /tmp/dsh-url.txt
```
