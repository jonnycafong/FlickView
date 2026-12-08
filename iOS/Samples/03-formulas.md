# 公式与图表

内联公式 $E = mc^2$，勾股定理 $a^2 + b^2 = c^2$。

## 积分

$$\int_0^1 x^2 \, dx = \frac{1}{3}$$

## 求和

$$\sum_{k=1}^{n} k = \frac{n(n+1)}{2}$$

## 流程图

```mermaid
graph LR
    A[打开] --> B[翻阅]
    B --> C[裁决]
    C --> A
```

## 时序

```mermaid
sequenceDiagram
    participant U as 用户
    participant V as 查看器
    U->>V: 按 →
    V-->>U: 下一张卡片
```

以上公式与图表应离线渲染，无需联网。
