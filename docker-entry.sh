#!/bin/bash

set -e

# Use login shell environment variables
source /etc/profile.d/cli.sh

# Usage instructions
usage () {
    echo "Usage: $0 OPTION..."
    echo "--branch            BRANCH          branch to clone"
    echo "--callback-url      URL             callback URL"
    echo "--commit            SHA             commit to check out"
    echo "--job-id            ID              job id"
    echo "--org               ORGANIZATION    organization name"
    echo "--pushed-at         DATETIME        date and time of push"
    echo "--repo              REPOSITORY      repository name"
    echo "--slug              SLUG            check50 slug"
    echo "--style50                           whether to use style50"
    echo "--token             TOKEN           GitHub access token used for cloning and pushing"
    echo "--help                              display help message"
    exit 1
}


# Get command-line args
while [ $# -gt 0 ]; do
    case $1 in
        --branch)
            shift
            BRANCH="$1"
            ;;

        --callback-url)
            shift
            CALLBACK_URL="$1"
            ;;

        --commit)
            shift
            COMMIT="$1"
            ;;

        --job-id)
            shift
            JOB_ID="$1"
            ;;

        --org)
            shift
            ORG="$1"
            ;;

        --pushed-at)
            shift
            PUSHED_AT="$1"
            ;;

        --repo)
            shift
            REPO="$1"
            ;;

        --slug)
            shift
            SLUG="$1"
            ;;

        --style50)
            STYLE=1
            ;;

        --token)
            shift
            TOKEN="$1"
            ;;

        *)
            usage
            ;;
    esac

    shift
done

# Clone repo
echo "Cloning $ORG/$REPO@$BRANCH..."
git clone --branch "$BRANCH" --single-branch "https://$TOKEN:x-oauth-basic@github.com/$ORG/$REPO.git"

# Checkout commit to be tested
echo "Changing directory to $REPO..."
cd $REPO

echo "Checking out $COMMIT..."
git checkout "$COMMIT"

# Construct tag name (note assumes system timezone is utc)
echo "Constructing tag name..."
TAG_NAME="$REPO-$BRANCH@$(date '+%Y%m%dT%H%M%S.%NZ')"
echo "Tag name is $TAG_NAME..."

# Squash commit
echo "Squashing commit..."
TAG_HASH="$(git commit-tree HEAD^{tree} -m "$TAG_NAME")"
echo "Tag hash is $TAG_HASH"

# Push tag
echo "Pushing tag $TAG_NAME ($TAG_HASH)..."
git push origin "$TAG_HASH:refs/tags/$TAG_NAME"

# Remove remote origin
echo "Removing remote origin..."
git remote remove origin

# Keep the tagged tree intact. Clean only this job's checkout before either grader
# scans it. Isolated mode prevents imports from the untrusted working directory.
# Pruning is an optimization: if it fails, grade the checkout as-is rather than
# abort after the tag is pushed and before the callback is sent.
echo "Pruning generated directories..."
python3 -I /clean-submission.py "$PWD" || echo "Pruning failed, grading the checkout as-is..."

function sandbox() {
    eval "CHECK50_PRIVATE_KEY= TOKEN= PYTHON_COLORS=0 $@"
}

# Get style50 result
STYLE50_RESULT_DEFAULT="null"
STYLE50_RESULT="$STYLE50_RESULT_DEFAULT"
if [ "$STYLE" == "1" ]; then
    echo "Running style50..."
    STYLE50_RESULT=$(sandbox 'style50 --verbose --ignore \*/.\* --output=json $PWD')
    if [ $? -ne 0 ]; then
        STYLE50_RESULT="$STYLE50_RESULT_DEFAULT"
    fi

    echo "style50 result is $STYLE50_RESULT"
else
    echo "STYLE is $STYLE. Skipping style50..."
fi

# Get check50 result
CHECK50_OUT="$(mktemp)"
echo -n "null" > "$CHECK50_OUT"

if [ -n "$SLUG" ]; then
    echo "Cloning checks at $SLUG..."
    cd ..
    CHECKS_DIR="$(python3 -c "import lib50, os, sys; lib50.set_local_path(os.getenv('CHECK50_PATH')); print(lib50.local(sys.argv[1], github_token=sys.argv[2], remove_origin=True))" "$SLUG" "$TOKEN")"
    cd $REPO

    RUNTIME_BIN="$(check50-runtime "$CHECKS_DIR")"
    if [ -n "$RUNTIME_BIN" ]; then
        echo "Checks at $CHECKS_DIR import TensorFlow, using the runtime at $RUNTIME_BIN..."
        export PATH="$RUNTIME_BIN:$PATH"
        # One check at a time. check50 otherwise runs one worker per CPU the node reports (2), and
        # each worker imports TensorFlow and transformers, which with the parent is more than the
        # job's 1 GiB: the pod is OOM-killed, the Job retries until its deadline, and the student
        # waits for a result that never comes. One worker peaks around 760 MiB; the pod has 1.2
        # CPUs, so parallelism was not buying anything anyway.
        export CHECK50_WORKERS=1
    fi

    echo "Running check50 ($(command -v check50), $(python3 --version))..."
    sandbox "check50 --local --no-download-checks --log-level=debug --output=json --output-file='$CHECK50_OUT' '$SLUG'" || true
else
    echo "slug is empty, skipping check50..."
fi

CHECK50_RESULT=$(cat $CHECK50_OUT)
echo "check50 result is $CHECK50_RESULT"

# Construct payload
PAYLOAD="{ \
    \"id\": \"$JOB_ID\", \
    \"org\": \"$ORG\", \
    \"repo\": \"$REPO\", \
    \"slug\": \"$BRANCH\", \
    \"commit_hash\": \"$COMMIT\", \
    \"style50\": $STYLE50_RESULT, \
    \"check50\": $CHECK50_RESULT, \
    \"tag_hash\": \"$TAG_HASH\", \
    \"pushed_at\": \"$PUSHED_AT\"
}"

echo "Payload is $PAYLOAD"
echo "Compacting payload..."
PAYLOAD="$(jq -c . <<<"$PAYLOAD")"
echo "Compact payload is $PAYLOAD"

echo "Signing payload..."
SIGNATURE="$(openssl dgst -sha512 -sigopt rsa_padding_mode:pss -sigopt rsa_pss_saltlen:-2 -sign <(echo -e "$CHECK50_PRIVATE_KEY") <(echo -n "$PAYLOAD") | openssl base64 -A)"

# Send payload to callback URL
echo "Sending payload to $CALLBACK_URL..."
echo -n "$PAYLOAD" | curl --header "Content-Type: application/json" --header "X-Payload-Signature: $SIGNATURE" --data @- "$CALLBACK_URL"
