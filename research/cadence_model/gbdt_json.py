"""Export a fitted sklearn HistGradientBoostingClassifier (binary) to plain JSON and score it
without sklearn or pickles (used by scorer.json kind "gbdt")."""
import numpy as np


def export(clf):
    trees = []
    for it in clf._predictors:
        nodes = it[0].nodes
        trees.append({"feature": nodes["feature_idx"].astype(int).tolist(),
                      "threshold": nodes["num_threshold"].astype(float).tolist(),
                      "left": nodes["left"].astype(int).tolist(), "right": nodes["right"].astype(int).tolist(),
                      "leaf": nodes["is_leaf"].astype(bool).tolist(), "value": nodes["value"].astype(float).tolist(),
                      "missing_left": nodes["missing_go_to_left"].astype(bool).tolist()})
    return {"baseline": float(np.ravel(clf._baseline_prediction)[0]), "trees": trees}


def raw(model, X):
    X = np.atleast_2d(np.asarray(X, dtype=np.float64))
    out = np.full(len(X), model["baseline"])
    for t in model["trees"]:
        feat, thr, left, right, leaf, val = (t["feature"], t["threshold"], t["left"], t["right"], t["leaf"], t["value"])
        for n in range(len(X)):
            k = 0
            while not leaf[k]:
                x = X[n, feat[k]]
                k = left[k] if (x <= thr[k] if not np.isnan(x) else t["missing_left"][k]) else right[k]
            out[n] += val[k]
    return out


def predict(model, X):
    return 1 / (1 + np.exp(-raw(model, X)))
