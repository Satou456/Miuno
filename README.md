# Miuno 部署仓库

[`deploy`](https://github.com/Satou456/Miuno/tree/deploy) 是默认分支，单独维护部署流程。
[`main`](https://github.com/Satou456/Miuno/tree/main) 只同步 [上游源码](https://github.com/PaloMiku/Miuno/tree/main)，不在该分支提交部署改动。请勿把上游源码合并进 `deploy`。

## 自动更新

[Sync upstream release](https://github.com/Satou456/Miuno/actions/workflows/sync-release.yml) 每小时第 17 分钟（UTC）检查上游。工作流只向本 Fork 写入：

1. 将 `main` 快进到上游最新提交。遇到分叉或权限限制时停止，不强制覆盖。
2. 选择上游最新正式版 `vX.Y.Z`。若本仓库已有相同标签，定时任务到此结束。若同名标签指向不同对象，工作流报错。
3. 从上游 Release 下载 Linux AMD64 完整包，核对校验和、清单、版本、标签提交和源码归属，再用专用 SSH 密钥发送给服务器。
4. 服务器只升级到更高版本。接收成功后，工作流才复制上游原始标签。若接收失败，下次定时检查可重试。

推送分支或标签不会触发部署。请保持 Fork 的上游 Release 工作流停用。若 GitHub 因仓库长期不活跃停用定时任务，在 Actions 页面重新启用。

## 手动运行

打开 **Actions → Sync upstream release → Run workflow**，选择 `deploy`：

- `stable`：同步源码并重新检查最新正式版，即使 Fork 已有标签也会发送安装包。
- `beta` 或 `rc`：仅本次使用该通道，不更新 `main`。可填写 `prerelease_tag` 指定已发布的版本，例如 `v0.1.5-beta.1`；留空则选择该通道最近发布的版本。

勾选 `sync_only` 后，工作流只检查所选版本，跳过部署和标签复制。`stable` 通道仍会将 `main` 快进到上游最新提交。

同一版本和提交只校验安装包与服务健康状态，不重启。接收端拒绝同版本不同提交，也不会降级。同一版本号下，Beta 早于 RC，RC 早于正式版。

## 服务器配置

服务器使用 Linux AMD64、Docker Compose 和 Python 3.12 以上版本。工作目录为 `~/miuno`，需备好 `ops/Dockerfile`、`ops/check.sh` 和共享表情资源。将 [接收脚本](scripts/miuno-cd-receive.sh) 安装到 `~/miuno/ops/cd-receive.sh`，授予执行权限。SSH 账户需有权运行 Docker Compose。

在 `~/.ssh/authorized_keys` 中限制部署公钥只能执行接收脚本。请替换下例中的绝对路径和公钥：

```text
restrict,command="/home/USER/miuno/ops/cd-receive.sh" ssh-ed25519 PUBLIC_KEY
```

升级时，接收脚本先备份数据库，再在端口 3100 启动候选容器。健康检查通过后才切换 Web 服务。切换失败时，脚本恢复原 Web 配置。预检期间可能已执行数据库迁移，数据库是否回滚需人工判断。备份保存在 `~/miuno/backup`，安装包解压到 `~/miuno/releases`，需定期检查磁盘空间。

## GitHub 配置

仓库的 Actions 密钥 `UPSTREAM_SYNC_TOKEN` 用于快进 `main` 和复制标签。使用仅授权本仓库的细粒度个人访问令牌，授予 `Contents` 和 `Workflows` 读写权限，以便同步包含工作流变更的提交。

生产环境 `production` 仅允许 `deploy` 分支访问。[部署工作流](.github/workflows/deploy.yml) 的 SSH 步骤读取以下环境密钥：

- `MIUNO_SSH_HOST`：服务器地址
- `MIUNO_SSH_USER`：部署账户
- `MIUNO_SSH_KEY`：专用 SSH 私钥
- `MIUNO_SSH_KNOWN_HOSTS`：服务器的 SSH 主机公钥记录

升级后检查 Actions 日志和站点的 `/readyz`。
