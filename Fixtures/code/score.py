# 竞品打分：价格、渠道、口碑加权
import json
from dataclasses import dataclass


@dataclass
class Rival:
    name: str
    price: float
    reach: int


def score(r: Rival) -> float:
    """价格越低、触达越广，威胁越大"""
    return 0.5 * (300 - r.price) / 300 + 0.5 * min(r.reach / 1e6, 1)


if __name__ == "__main__":
    rivals = [Rival("A", 259, 420000), Rival("B", 199, 1300000)]
    print(json.dumps({r.name: round(score(r), 3) for r in rivals}))
