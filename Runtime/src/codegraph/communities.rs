//! MS10: communities of the whole map: systems (owners) whose files import
//! each other more than the rest, found by Louvain modularity over the owner
//! graph (undirected; a pair's weight its file edges, both directions). The
//! result is a function of the graph: nodes are visited in owner order, ties
//! go to the lowest community, and the passes are bounded. They colour the
//! whole map; they move nothing.
use std::collections::BTreeMap;

/// Local-move passes over the nodes at most, per level.
const PASSES: usize = 20;
/// Aggregation levels at most.
const LEVELS: usize = 10;

/// An undirected weighted graph over `0..n`: `edges[a]` is `b → weight`
/// (both directions, no self loops on input).
pub struct Graph {
    pub edges: Vec<BTreeMap<usize, f64>>,
}

/// Each node's community (`0..k`, numbered by first appearance in node order).
pub fn louvain(graph: &Graph) -> Vec<usize> {
    let n = graph.edges.len();
    let mut membership: Vec<usize> = (0..n).collect();
    // The graph of the current level: node -> neighbour -> weight, and self loops.
    let mut level: Vec<BTreeMap<usize, f64>> = graph.edges.clone();
    let mut loops = vec![0.0; n];
    for _ in 0..LEVELS {
        let assignment = one_level(&level, &loops);
        let moved = assignment.iter().enumerate().any(|(i, c)| *c != i);
        // Renumber this level's communities by first appearance.
        let mut renumber = BTreeMap::new();
        let community: Vec<usize> = assignment
            .iter()
            .map(|c| {
                let next = renumber.len();
                *renumber.entry(*c).or_insert(next)
            })
            .collect();
        for m in membership.iter_mut() {
            *m = community[*m];
        }
        if !moved {
            break;
        }
        // Aggregate: one node a community.
        let k = renumber.len();
        let mut next = vec![BTreeMap::<usize, f64>::new(); k];
        let mut next_loops = vec![0.0; k];
        for (a, row) in level.iter().enumerate() {
            let ca = community[a];
            next_loops[ca] += loops[a];
            for (&b, &w) in row {
                let cb = community[b];
                if ca == cb {
                    // Each internal edge is seen from both ends.
                    next_loops[ca] += w / 2.0;
                } else {
                    *next[ca].entry(cb).or_default() += w;
                }
            }
        }
        level = next;
        loops = next_loops;
    }
    // Final numbering by first appearance in node order.
    let mut renumber = BTreeMap::new();
    membership
        .iter()
        .map(|c| {
            let next = renumber.len();
            *renumber.entry(*c).or_insert(next)
        })
        .collect()
}

/// One level's local moves: each node to the neighbouring community with the
/// best modularity gain, in node order, until a pass moves nothing.
fn one_level(edges: &[BTreeMap<usize, f64>], loops: &[f64]) -> Vec<usize> {
    let n = edges.len();
    let degree: Vec<f64> = (0..n)
        .map(|i| edges[i].values().sum::<f64>() + 2.0 * loops[i])
        .collect();
    let total: f64 = degree.iter().sum::<f64>();
    if total <= 0.0 {
        return (0..n).collect();
    }
    let m2 = total; // 2m
    let mut community: Vec<usize> = (0..n).collect();
    let mut tot: Vec<f64> = degree.clone();
    for _ in 0..PASSES {
        let mut moved = false;
        for i in 0..n {
            let own = community[i];
            // Weights from i to each neighbouring community.
            let mut links: BTreeMap<usize, f64> = BTreeMap::new();
            for (&j, &w) in &edges[i] {
                *links.entry(community[j]).or_default() += w;
            }
            tot[own] -= degree[i];
            let gain = |c: usize, k_in: f64| k_in - tot[c] * degree[i] / m2;
            let mut best = own;
            let mut best_gain = gain(own, *links.get(&own).unwrap_or(&0.0));
            for (&c, &k_in) in &links {
                let g = gain(c, k_in);
                // Strictly better only: ties stay (communities come in ascending order).
                if g > best_gain + 1e-12 {
                    best = c;
                    best_gain = g;
                }
            }
            tot[best] += degree[i];
            if best != own {
                community[i] = best;
                moved = true;
            }
        }
        if !moved {
            break;
        }
    }
    community
}

#[cfg(test)]
mod tests {
    use super::*;

    fn graph(n: usize, pairs: &[(usize, usize, f64)]) -> Graph {
        let mut edges = vec![BTreeMap::new(); n];
        for &(a, b, w) in pairs {
            *edges[a].entry(b).or_default() += w;
            *edges[b].entry(a).or_default() += w;
        }
        Graph { edges }
    }

    #[test]
    fn two_triangles_joined_by_one_edge_are_two_communities() {
        let g = graph(
            6,
            &[
                (0, 1, 5.0),
                (1, 2, 5.0),
                (0, 2, 5.0),
                (3, 4, 5.0),
                (4, 5, 5.0),
                (3, 5, 5.0),
                (2, 3, 1.0),
            ],
        );
        let c = louvain(&g);
        assert_eq!(c[0], c[1]);
        assert_eq!(c[1], c[2]);
        assert_eq!(c[3], c[4]);
        assert_eq!(c[4], c[5]);
        assert_ne!(c[0], c[3]);
        assert_eq!(c[0], 0, "numbered by first appearance");
    }

    #[test]
    fn the_result_is_a_function_of_the_graph() {
        let pairs: Vec<(usize, usize, f64)> = (0..40)
            .flat_map(|i| [(i, (i + 1) % 40, 3.0), (i, (i * 7 + 3) % 40, 1.0)])
            .filter(|(a, b, _)| a != b)
            .collect();
        let first = louvain(&graph(40, &pairs));
        let mut reversed = pairs.clone();
        reversed.reverse();
        assert_eq!(
            louvain(&graph(40, &reversed)),
            first,
            "input order doesn't matter"
        );
    }

    #[test]
    fn an_empty_graph_is_one_community_a_node() {
        assert_eq!(louvain(&graph(3, &[])), vec![0, 1, 2]);
        assert!(louvain(&Graph { edges: vec![] }).is_empty());
    }
}
