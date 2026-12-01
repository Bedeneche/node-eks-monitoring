// CI pipeline (Continuous Integration + the hand-off to GitOps).
//   test -> SonarQube quality gate -> build image -> Trivy scan -> push to ECR -> commit new image tag to Git
// Deployment itself is NOT done here: Argo CD watches Git and deploys the new tag (see README, "How it works").
//
// Jenkins credentials to create once (Manage Jenkins -> Credentials -> Global):
//   sonar-token  : "Secret text"            -> token generated in SonarQube (My Account -> Security)
//   github-creds : "Username with password" -> GitHub username + a Personal Access Token with repo write access
// AWS access needs no credentials: the Jenkins EC2 instance role (terraform/jenkins.tf) is used.
pipeline {
    agent any                                   // run on the Jenkins server itself

    options {
        timestamps()
        disableConcurrentBuilds()               // never run two builds at once
        timeout(time: 40, unit: 'MINUTES')
        buildDiscarder(logRotator(numToKeepStr: '15'))
    }

    triggers {
        // Poll GitHub every ~2 minutes. (A webhook would need port 8080 open to GitHub's IP ranges;
        // polling keeps Jenkins reachable only from your own IP.)
        pollSCM('H/2 * * * *')
    }

    environment {
        AWS_DEFAULT_REGION = 'us-east-1'
        ECR_REPO           = 'node-repo'                       // must match var.ecr_repo_name
        GITOPS_BRANCH      = 'main'                            // branch Argo CD watches
        SONAR_HOST_URL     = 'http://localhost:9000'           // SonarQube runs on this same machine
        SONAR_PROJECT_KEY  = 'node-eks-monitoring'
        // Ask AWS for the account id (uses the instance role) instead of storing it as a credential
        AWS_ACCOUNT_ID     = sh(returnStdout: true, script: 'aws sts get-caller-identity --query Account --output text').trim()
        REPOSITORY_URI     = "${AWS_ACCOUNT_ID}.dkr.ecr.${AWS_DEFAULT_REGION}.amazonaws.com/${ECR_REPO}"
    }

    stages {
        stage('Checkout') {
            steps {
                checkout scm
                script {
                    // Unique, traceable image tag: build number + short git commit (ECR tags are immutable)
                    def sha = sh(returnStdout: true, script: 'git rev-parse --short HEAD').trim()
                    env.IMAGE_TAG = "${env.BUILD_NUMBER}-${sha}"

                    // Loop guard: the commit this pipeline pushes at the end contains "[skip ci]".
                    // When polling sees that commit, we stop instead of building forever.
                    def msg = sh(returnStdout: true, script: 'git log -1 --pretty=%s').trim()
                    env.SKIP_BUILD = msg.contains('[skip ci]') ? 'true' : 'false'
                    if (env.SKIP_BUILD == 'true') {
                        currentBuild.description = 'skipped: commit made by the pipeline itself'
                        echo 'Last commit is a pipeline GitOps commit ([skip ci]): nothing to build.'
                    }
                }
            }
        }

        stage('Test') {
            when { environment name: 'SKIP_BUILD', value: 'false' }
            steps {
                // Tests run in a throw-away Node container (Jenkins needs no Node installed)
                sh '''
                    docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp \
                      -v "$PWD/app":/app -w /app node:22-alpine \
                      sh -c "npm ci && npm test"
                '''
            }
        }

        stage('SonarQube Analysis + Quality Gate') {
            when { environment name: 'SKIP_BUILD', value: 'false' }
            steps {
                withCredentials([string(credentialsId: 'sonar-token', variable: 'SONAR_TOKEN')]) {
                    // The scanner uploads the code analysis to SonarQube.
                    // qualitygate.wait=true makes the build FAIL if the quality gate fails.
                    sh '''
                        docker run --rm --network host -u "$(id -u):$(id -g)" \
                          -e SONAR_TOKEN -e SONAR_HOST_URL -e SONAR_USER_HOME=/tmp/.sonar \
                          -v "$PWD/app":/usr/src \
                          sonarsource/sonar-scanner-cli \
                          -Dsonar.projectKey=$SONAR_PROJECT_KEY \
                          -Dsonar.sources=. \
                          -Dsonar.working.directory=/tmp/scanner-work \
                          -Dsonar.exclusions=node_modules/**,**/*.test.js \
                          -Dsonar.qualitygate.wait=true
                    '''
                }
            }
        }

        stage('Build Docker Image') {
            when { environment name: 'SKIP_BUILD', value: 'false' }
            steps {
                sh '''
                    docker build -t $ECR_REPO:$IMAGE_TAG app/
                    docker tag $ECR_REPO:$IMAGE_TAG $REPOSITORY_URI:$IMAGE_TAG
                '''
            }
        }

        stage('Trivy Scan') {
            when { environment name: 'SKIP_BUILD', value: 'false' }
            steps {
                sh '''
                    # Report HIGH and CRITICAL findings (informational)
                    trivy image --severity HIGH,CRITICAL --ignore-unfixed $REPOSITORY_URI:$IMAGE_TAG
                    # FAIL the build on a CRITICAL vulnerability that has a fix available
                    trivy image --severity CRITICAL --ignore-unfixed --exit-code 1 $REPOSITORY_URI:$IMAGE_TAG
                '''
            }
        }

        stage('Push to ECR') {
            when { environment name: 'SKIP_BUILD', value: 'false' }
            steps {
                sh '''
                    aws ecr get-login-password --region $AWS_DEFAULT_REGION \
                      | docker login --username AWS --password-stdin $REPOSITORY_URI
                    docker push $REPOSITORY_URI:$IMAGE_TAG
                '''
            }
        }

        stage('Update GitOps Manifest') {
            when { environment name: 'SKIP_BUILD', value: 'false' }
            steps {
                withCredentials([usernamePassword(credentialsId: 'github-creds',
                                                  usernameVariable: 'GIT_USER',
                                                  passwordVariable: 'GIT_TOKEN')]) {
                    sh '''
                        set -e
                        # Build an authenticated push URL from the repo Jenkins cloned
                        REPO_PATH=$(git config --get remote.origin.url | sed -E 's#^https?://([^@]*@)?##')
                        PUSH_URL="https://${GIT_USER}:${GIT_TOKEN}@${REPO_PATH}"

                        # Point kustomization.yaml at the image we just pushed
                        sed -i "s|newName: .*|newName: ${REPOSITORY_URI}|; s|newTag: .*|newTag: ${IMAGE_TAG}|" K8s/kustomization.yaml

                        git config user.name  "jenkins"
                        git config user.email "jenkins@localhost"
                        git add K8s/kustomization.yaml
                        git commit -m "ci: deploy node-app ${IMAGE_TAG} [skip ci]"

                        # Push; if someone pushed meanwhile, rebase once and retry
                        git push "$PUSH_URL" HEAD:${GITOPS_BRANCH} || {
                          git pull --rebase "$PUSH_URL" ${GITOPS_BRANCH}
                          git push "$PUSH_URL" HEAD:${GITOPS_BRANCH}
                        }
                    '''
                }
            }
        }
    }

    post {
        always {
            // Free disk space on the Jenkins server
            sh '''
                docker rmi $REPOSITORY_URI:$IMAGE_TAG $ECR_REPO:$IMAGE_TAG || true
                docker image prune -f || true
            '''
        }
        success {
            echo "Image ${env.IMAGE_TAG} pushed and committed. Argo CD will deploy it within ~3 minutes."
        }
    }
}
